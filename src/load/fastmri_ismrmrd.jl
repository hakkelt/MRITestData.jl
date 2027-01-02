# Convert a fastMRI-layout `.h5` member into a cached Cartesian ISMRMRD `.h5`. The file is
# read by `_read_fastmri_layout` (src/load/fastmri_layout.jl); the axis orders it leaves
# alone are (h5py / Python row-major, so Julia reads them reversed):
#   • `kspace`          — multicoil: on-disk (slice, coil, kx, ky) → Julia (ky, kx, coil, slice)
#                         singlecoil: on-disk (slice, kx, ky)       → Julia (ky, kx, slice)
#   • `mask`            — 1-D Float32 (ky,), 0/1; marks acquired phase-encode lines.
#                         Present for test-split data (prospectively undersampled for the
#                         fastMRI challenge); absent for fully-sampled train/val data.
#
# Conversion:
#   1. Read kspace, mask (if any), and ISMRMRD header from the h5 file.
#   2. Parse encodedSpace, reconSpace, FOVs, and kspace_encoding_step_1 limits from the
#      embedded XML header.  These give the correct enc_lim center and the true reconSize
#      (fastMRI brain: reconSize y=408 vs encodedSize y=213; knee: 320×320 vs 640×322).
#   3. Compute the offset: 0-indexed h5 ky position of DC minus enc_lim_center.
#      Assign kspace_encode_step_1 = (ky_0indexed) - offset.
#   4. Include profiles only for ky positions where mask[ky] = 1 (or non-zero energy when
#      no mask field is present).  Discard positions outside [lim_min, lim_max].
#   5. Write ISMRMRD with correct params from the scanner header.

# Parse key acquisition parameters from the ISMRMRD XML header embedded in fastMRI h5 files.
function _fastmri_parse_header(xml::AbstractString)
    function _mat(s)
        m = match(r"<matrixSize>\s*<x>(\d+)</x>\s*<y>(\d+)</y>"s, s)
        m === nothing && return nothing, nothing
        return parse(Int, m.captures[1]), parse(Int, m.captures[2])
    end
    # Thickness of a slice: field of view over matrix size in z. The reconstructed space has it; the
    # encoded space of some scans is 1.5 times as thick.
    function _thickness(s)
        size_z = match(r"<matrixSize>.*?<z>(\d+)</z>"s, s)
        fov_z = match(r"<fieldOfView_mm>.*?<z>([\d.]+)</z>"s, s)
        (size_z === nothing || fov_z === nothing) && return nothing
        thickness = parse(Float64, something(fov_z[1])) / parse(Int, something(size_z[1]))
        return isfinite(thickness) && thickness > 0 ? thickness : nothing
    end
    function _fov(s)
        m = match(r"<fieldOfView_mm>\s*<x>([\d.]+)</x>\s*<y>([\d.]+)</y>"s, s)
        m === nothing && return nothing, nothing
        return parse(Float64, m.captures[1]), parse(Float64, m.captures[2])
    end
    function _lim(xml, tag)
        m = match(
            Regex("<$tag>.*?<minimum>(\\d+)</minimum>.*?<maximum>(\\d+)</maximum>.*?<center>(\\d+)</center>", "s"),
            xml,
        )
        m === nothing && return nothing, nothing, nothing
        return parse(Int, m.captures[1]), parse(Int, m.captures[2]), parse(Int, m.captures[3])
    end

    function _tag(xml, tag)
        m = match(Regex("<$tag>\\s*(.*?)\\s*</$tag>", "s"), xml)
        return m === nothing ? nothing : String(something(m.captures[1]))
    end
    _num(::Type{T}, s) where {T} = s === nothing ? nothing : tryparse(T, s)

    enc_m = match(r"<encodedSpace>(.*?)</encodedSpace>"s, xml)
    recon_m = match(r"<reconSpace>(.*?)</reconSpace>"s, xml)

    enc_nx, enc_ny = enc_m !== nothing ? _mat(enc_m.match) : (nothing, nothing)
    enc_fov_x, enc_fov_y = enc_m !== nothing ? _fov(enc_m.match) : (nothing, nothing)
    recon_nx, recon_ny = recon_m !== nothing ? _mat(recon_m.match) : (nothing, nothing)
    recon_fov_x, recon_fov_y = recon_m !== nothing ? _fov(recon_m.match) : (nothing, nothing)
    lim_min, lim_max, lim_ctr = _lim(xml, "kspace_encoding_step_1")
    # Zero stands for a parameter that the sequence does not have.
    _positive(tag) = (v = _num(Float64, _tag(xml, tag)); v === nothing || v <= 0 ? nothing : v)

    return (
        enc_nx = enc_nx, enc_ny = enc_ny,
        enc_fov_x = enc_fov_x, enc_fov_y = enc_fov_y,
        recon_nx = recon_nx, recon_ny = recon_ny,
        recon_fov_x = recon_fov_x, recon_fov_y = recon_fov_y,
        lim_min = lim_min, lim_max = lim_max, lim_ctr = lim_ctr,
        vendor = _tag(xml, "systemVendor"), model = _tag(xml, "systemModel"),
        field_strength = _num(Float64, _tag(xml, "systemFieldStrength_T")),
        h1_frequency = _num(Int, _tag(xml, "H1resonanceFrequency_Hz")),
        thickness = something(
            recon_m === nothing ? nothing : _thickness(recon_m.match),
            enc_m === nothing ? nothing : _thickness(enc_m.match), Some(nothing),
        ),
        sequence = (
            TR = _positive("TR"), TE = _positive("TE"), TI = _positive("TI"), flipAngle_deg = _positive("flipAngle_deg"),
            protocolName = _tag(xml, "protocolName"), institutionName = _tag(xml, "institutionName"),
        ),
    )
end

# Permute HDF5-read kspace into canonical (nx=kx, ny=ky, nc, nz, nt).
# h5py on-disk: multicoil (slice, coil, kx, ky) → Julia (ky, kx, coil, slice) — 4-D.
#               singlecoil (slice, kx, ky)       → Julia (ky, kx, slice)       — 3-D.
#               prostate (average, slice, coil, kx, ky)  → Julia (ky, kx, coil, slice, average) — 5-D.
# The last axis of a prostate diffusion file holds images of different b-values and diffusion
# directions: with `separate_images = true` it is kept as `nt`. In a T2 file it holds
# averages of one image that sample different lines: they are averaged line by line.
function _fastmri_canonical_kspace(a::AbstractArray; separate_images::Bool = false)
    if ndims(a) == 4
        p = permutedims(a, (2, 1, 3, 4))   # (kx, ky, coil, slice)
        nx, ny, nc, nz = size(p)
        return reshape(p, nx, ny, nc, nz, 1)
    elseif ndims(a) == 3
        p = permutedims(a, (2, 1, 3))       # (kx, ky, slice); insert nc=1
        nx, ny, nz = size(p)
        return reshape(p, nx, ny, 1, nz, 1)
    elseif ndims(a) == 5
        # Lazy, because a copy of a diffusion file would take another 5 GB.
        separate_images && return PermutedDimsArray(a, (2, 1, 3, 4, 5))
        p = permutedims(dropdims(sum(a; dims = 5); dims = 5), (2, 1, 3, 4))
        for ky in axes(a, 1)
            n = count(t -> any(!iszero, @view a[ky, :, :, :, t]), axes(a, 5))
            n > 1 && (@view(p[:, ky, :, :]) ./= n)
        end
        return reshape(p, size(p)..., 1)
    else
        error("expected 3-D (singlecoil), 4-D (multicoil), or 5-D (prostate) fastMRI kspace, got $(ndims(a))-D")
    end
end

# The breast release ships radial spokes without a stored trajectory, so the acquisition's
# own golden-angle scheme is reconstructed here: spoke `ky` (1-indexed) is rotated by
# `(ky - 1) * 111.246°`, sampled uniformly from -0.5 to 0.5 across the readout and placed at
# height `kz`, in cycles per slice. This
# synthesises k-space coordinates the file omits — it is part of the acquisition, not a
# reconstruction step.
function _fastmri_radial_spoke(ky::Int, nx::Int, center::Int, kz::Float32)
    angle = (ky - 1) * 111.246f0 * pi / 180.0f0
    sa, ca = sincos(angle)
    traj = Matrix{Float32}(undef, 3, nx)
    for s in 1:nx
        # Position relative to center: s is 1-indexed, center is 0-indexed, so r runs from
        # approximately -0.5 to 0.5.
        r = (s - 1 - center) / Float32(nx)
        traj[1, s] = r * ca
        traj[2, s] = r * sa
        traj[3, s] = kz
    end
    return traj
end

# The breast files are stacks of stars: 83 partitions along kz with the center of k-space in
# the 32nd, zero-filled to 192 slices by the reference reconstruction of the dataset
# (https://github.com/eddysolo/demo_dce_recon).
const _FASTMRI_BREAST_KZ_CENTER = 31
const _FASTMRI_BREAST_SLICES = 192

function _convert(::Val{:fastmri}, e::DatasetEntry, original::AbstractString, dest::AbstractString)
    raw = _read_fastmri_layout(original)
    mask_raw = raw.mask

    k = _fastmri_canonical_kspace(raw.kspace; separate_images = e.contrast === :diffusion)
    nx, ny, nc, nz, nt = size(k)

    # Always returns a NamedTuple; every field is `nothing` when the header is absent or
    # a sub-pattern does not match, so call sites just `something(hdr.x, default)`.
    hdr = _fastmri_parse_header(raw.header)

    # Encoding limits from scanner header; fall back to centered fully-sampled defaults.
    lim_ctr = something(hdr.lim_ctr, div(ny, 2))
    lim_min = something(hdr.lim_min, 0)
    lim_max = something(hdr.lim_max, ny - 1)

    # Offset: DC is at 0-indexed h5 ky position (ny÷2), mapped to kspace_encode_step_1 = lim_ctr.
    # step = (ky_0indexed) - offset  where  offset = (ny÷2) - lim_ctr.
    offset = div(ny, 2) - lim_ctr

    # Acquired ky positions (1-indexed) from h5 mask, or from non-zero kspace rows.
    acq_ky = if mask_raw !== nothing && length(mask_raw) == ny
        findall(!iszero, mask_raw)
    else
        Int[ky for ky in 1:ny if any(!iszero, @view k[:, ky, :, :, :])]
    end

    # Discard positions outside the valid encoding range.
    valid_ky = filter(acq_ky) do ky
        step = (ky - 1) - offset
        lim_min <= step <= lim_max
    end

    # Build ISMRMRD profiles with correct kspace_encode_step_1 values.
    is_radial = e.trajectory in (:radial, :goldenangle)
    center = div(nx, 2)
    profiles = Profile[]
    counter = UInt32(0)
    for t in 1:nt, z in 1:nz, ky in valid_ky
        counter += UInt32(1)
        data = ComplexF32.(@view k[:, ky, :, z, t])  # (nx, nc)
        traj_mat = if is_radial
            kz = (z - 1 - _FASTMRI_BREAST_KZ_CENTER) / Float32(_FASTMRI_BREAST_SLICES)
            _fastmri_radial_spoke(ky, nx, center, kz)
        else
            Matrix{Float32}(undef, 0, 0)
        end
        head = _acquisition_header(;
            nx = nx, nc = nc, step = (ky - 1) - offset,
            step_2 = is_radial ? z - 1 : 0, slice = is_radial ? 0 : z - 1,
            repetition = t - 1, counter = counter,
            traj_dims = is_radial ? 3 : 0,
            sample_time_us = is_radial ? 1.0f0 : 0.0f0,
        )
        push!(profiles, Profile(head, traj_mat, data))
    end

    # FOV and recon matrix from scanner header; fall back to kspace dimensions.
    enc_nx = something(hdr.enc_nx, nx)
    enc_ny = something(hdr.enc_ny, ny)
    recon_nx = something(hdr.recon_nx, enc_nx)
    recon_ny = something(hdr.recon_ny, enc_ny)

    if is_radial
        # Radial datasets span a circle, so the encoded and recon spaces must be square
        # to prevent squishing the image (e.g. Breast has nx=640 samples, ny=288 spokes,
        # but the FOV should be 640x640).
        enc_ny = enc_nx
        recon_ny = recon_nx
    elseif enc_ny >= 2ny
        # Diffusion headers give twice as many encoded lines (300) as the k-space, its encoding
        # limits and the coil maps of the file have (150). The lines are 1/300 mm apart, so the
        # encoded field of view is 300 mm: the pixel size of the recon space times 150.
        enc_ny = ny
    end

    enc_fov_x = something(hdr.enc_fov_x, Float64(nx))
    enc_fov_y = something(hdr.enc_fov_y, Float64(enc_ny))
    recon_fov_x = something(hdr.recon_fov_x, enc_fov_x)
    recon_fov_y = something(hdr.recon_fov_y, enc_fov_y)
    enc_ny == hdr.enc_ny || is_radial || hdr.recon_fov_y === nothing ||
        (enc_fov_y = recon_fov_y / recon_ny * enc_ny)
    # Slices, or partitions of the single slab of a stack of stars.
    nslices, size_z = is_radial ? (1, _FASTMRI_BREAST_SLICES) : (nz, nz)
    fov_z = is_radial ? Float64(size_z) : _slab_mm(nz, something(hdr.thickness, e.slice_thickness_mm, Some(nothing)))
    params = _ismrmrd_params(;
        nx = nx, ny = ny, nz = nslices, nt = 1, nc = nc,
        trajectory = string(e.trajectory),
        enc_size = [enc_nx, enc_ny, size_z],
        recon_size = [recon_nx, recon_ny, size_z],
        enc_fov = [enc_fov_x, enc_fov_y, fov_z],
        recon_fov = [recon_fov_x, recon_fov_y, fov_z],
        nrep = nt,
        field_strength_T = something(hdr.field_strength, e.field_strength, Some(nothing)),
        h1_frequency_hz = hdr.h1_frequency,
        vendor = something(hdr.vendor, _vendor_name(e), Some(nothing)),
        model = something(hdr.model, e.scanner_model, Some(nothing)),
        enc_lim_1 = MRIBase.Limit(lim_min, lim_max, lim_ctr),
        enc_lim_2 = is_radial ? MRIBase.Limit(0, nz - 1, _FASTMRI_BREAST_KZ_CENTER) : MRIBase.Limit(0, 0, 0),
        slice_center = div(nslices - 1, 2),
        sequence = _sequence_params(e, hdr.sequence),
    )
    return _write_ismrmrd(dest, params, profiles)
end
