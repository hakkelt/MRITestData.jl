# Convert CMRxRecon2024 MATLAB k-space (+ undersampling mask) into a valid ISMRMRD
# `.h5` file, so CMRxRecon entries flow through the same `load_raw` pipeline as every
# other source. The raw `.mat` files hold a k-space array (`kus` for undersampled,
# `kspace_full` for FullSample) shaped (nx,ny,nc,nz,nt) (4D, no nt, for BlackBlood);
# the undersampling pattern lives in a *separate* mask file (variable `mask`, 2D
# (nx,ny) for Task1, 3D (nx,ny,nt) for Task2) that we pair by filename. See docs/src
# and CLAUDE.md.
#
# All CMRxRecon2024 data is Cartesian k-space — the Uniform/ktUniform/ktGaussian and
# (pseudo-)ktRadial labels are *sampling masks*, not non-Cartesian trajectories. We
# store every acquisition as a Cartesian ISMRMRD: one profile per acquired phase-encode
# line (frame → contrast, slice → slice). A line counts as acquired if the mask selects
# any sample in it; the readout itself carries the `kus` values (already zero-filled at
# unsampled points).

# ── Reading the .mat arrays ─────────────────────────────────────────────────────

function _cmrxrecon_kspace(d::AbstractDict)
    k = nothing
    for key in ("kus", "kspace_full", "Recon_ks")
        if haskey(d, key)
            k = d[key]
            break
        end
    end

    if k !== nothing
        if haskey(d, "Calib")
            return k, d["Calib"]
        end
        return k, nothing
    end

    haskey(d, "Calib") && return d["Calib"], nothing

    arrs = [v for v in values(d) if v isa AbstractArray{<:Number}]
    length(arrs) == 1 && return only(arrs), nothing
    return error("could not identify the k-space variable in the .mat file (keys = $(collect(keys(d))))")
end

# Reshape to a canonical 5D (nx,ny,nc,nz,nt); BlackBlood is 4D (no temporal axis).
function _cmrxrecon_as5d(k::AbstractArray)
    nd = ndims(k)
    nd == 5 && return k
    nd == 4 && return reshape(k, size(k, 1), size(k, 2), size(k, 3), size(k, 4), 1)
    return error("expected 4D or 5D CMRxRecon k-space, got $(nd)D")
end

# Normalise the mask to a Bool (nx,ny,nmt) array (nmt ∈ {1, nt}).
function _cmrxrecon_mask3(mask::AbstractArray, nx::Int, ny::Int)
    mb = mask .!= 0
    if ndims(mb) == 2
        size(mb) == (nx, ny) || error("mask size $(size(mb)) does not match k-space ($nx, $ny)")
        return reshape(mb, nx, ny, 1)
    elseif ndims(mb) == 3
        (size(mb, 1) == nx && size(mb, 2) == ny) || error("mask size $(size(mb)) does not match k-space ($nx, $ny)")
        return mb
    end
    return error("mask must be 2D or 3D, got $(ndims(mb))D")
end

# ── Profile builder ─────────────────────────────────────────────────────────────

# Cartesian: one whole-line profile per acquired (frame → contrast, slice, ky). A line
# is acquired if the mask selects any sample in it. Real slice/contrast indices (MRIBase
# handles multi-slice Cartesian); repetition stays 0.
function _cmrxrecon_cartesian_profiles(k, mb, nx, ny, nc, nz, nt, nmt; ky_offset::Int = 0, flags::UInt64 = UInt64(0), start_counter::UInt32 = UInt32(0))
    profiles = Profile[]
    counter = start_counter
    for t in 1:nt
        mt = nmt == 1 ? 1 : t
        kys = [ky for ky in 1:size(mb, 2) if any(@view mb[:, ky, mt])]
        for z in 1:nz, ky in kys
            line = @view k[:, ky, :, z, t]     # (nx, nc)
            counter += UInt32(1)
            head = _acquisition_header(;
                nx = nx, nc = nc, step = ky + ky_offset - 1,
                slice = z - 1, contrast = t - 1, counter = counter, flags = flags,
            )
            push!(profiles, Profile(head, Matrix{Float32}(undef, 0, 0), ComplexF32.(line)))
        end
    end
    return profiles, counter
end

_cmrxrecon_nonzero_line(a, ky, z, t) = any(!iszero, @view a[:, ky, :, z, t])

# Phase-encode offset `o` at which the calibration array `c` duplicates imaging lines of
# `k` (both (nx, ny, nc, nz, nt)): every non-zero calibration line `j` lies on the grid
# (`1 ≤ j + o ≤ ny`) and equals imaging line `j + o` of the same slice and frame wherever
# that imaging line is non-zero, and at least one such pair exists. Returns `nothing` when
# no offset, or more than one, satisfies this; the calibration data is then not a copy of
# the imaging grid.
function _cmrxrecon_calib_offset(k::AbstractArray, c::AbstractArray)
    ndims(k) == ndims(c) == 5 || return nothing
    all(d -> size(k, d) == size(c, d), (1, 3, 4, 5)) || return nothing
    ny = size(k, 2)
    same(j, ky, z, t) = (@view c[:, j, :, z, t]) == (@view k[:, ky, :, z, t])

    # Candidate offsets: the imaging lines equal to the first calibration line that has any.
    candidates = Int[]
    for t in axes(c, 5), z in axes(c, 4), j in axes(c, 2)
        _cmrxrecon_nonzero_line(c, j, z, t) || continue
        for ky in 1:ny
            _cmrxrecon_nonzero_line(k, ky, z, t) && same(j, ky, z, t) && push!(candidates, ky - j)
        end
        isempty(candidates) || break
    end

    consistent = filter(candidates) do o
        overlaps = 0
        for t in axes(c, 5), z in axes(c, 4), j in axes(c, 2)
            _cmrxrecon_nonzero_line(c, j, z, t) || continue
            ky = j + o
            1 <= ky <= ny || return false
            _cmrxrecon_nonzero_line(k, ky, z, t) || continue
            same(j, ky, z, t) || return false
            overlaps += 1
        end
        return overlaps > 0
    end
    return length(consistent) == 1 ? only(consistent) : nothing
end

# Profiles for imaging k-space `k` whose calibration array `c` duplicates its central lines
# at phase-encode offset `offset` (see `_cmrxrecon_calib_offset`). Every slice of a frame
# gets the same phase-encode steps, as MRIBase's `AcquisitionData` reads all slices of a
# contrast through the sampling pattern of its first slice. The ACS steps of a frame are
# the lines on which any slice has non-zero calibration data. An imaging line on an ACS
# step is flagged ACQ_IS_PARALLEL_CALIBRATION_AND_IMAGING; an ACS step the mask leaves out
# becomes its own profile, flagged ACQ_IS_PARALLEL_CALIBRATION, holding the calibration data.
function _cmrxrecon_profiles_with_calib(k, mb, c, offset::Int, nx, ny, nc, nz, nt, nmt)
    profiles = Profile[]
    counter = UInt32(0)
    for t in 1:nt
        mt = nmt == 1 ? 1 : t
        imaging = Set(ky for ky in 1:ny if any(@view mb[:, ky, mt]))
        acs = Set(j + offset for j in axes(c, 2) if any(z -> _cmrxrecon_nonzero_line(c, j, z, t), 1:nz))
        steps = sort!(collect(union(imaging, acs)))
        for z in 1:nz, ky in steps
            if ky in imaging
                line = @view k[:, ky, :, z, t]
                flags = ky in acs ? MRIFiles.ACQ_IS_PARALLEL_CALIBRATION_AND_IMAGING : UInt64(0)
            else
                line = @view c[:, ky - offset, :, z, t]
                flags = MRIFiles.ACQ_IS_PARALLEL_CALIBRATION
            end
            counter += UInt32(1)
            head = _acquisition_header(;
                nx = nx, nc = nc, step = ky - 1,
                slice = z - 1, contrast = t - 1, counter = counter, flags = flags,
            )
            push!(profiles, Profile(head, Matrix{Float32}(undef, 0, 0), ComplexF32.(line)))
        end
    end
    return profiles, counter
end

# Pearson correlation of the square-root energies of `ref` and `mov` over the positions
# `i` (in `mov`'s non-zero support) whose shifted position `i + s` is marked in
# `usable`, maximized over every shift `s` that keeps the whole support of `mov` inside
# `ref`. Returns that `s`, or `nothing` when no shift has at least three usable positions
# or every correlation is undefined (a constant profile).
function _cmrxrecon_profile_shift(ref::AbstractVector, mov::AbstractVector, usable::AbstractVector{Bool})
    support = findall(>(0), mov)
    isempty(support) && return nothing
    lo, hi = first(support), last(support)
    best, best_s = -Inf, nothing
    for s in (firstindex(ref) - lo):(lastindex(ref) - hi)
        idx = [i for i in lo:hi if usable[i + s]]
        length(idx) >= 3 || continue
        a, b = sqrt.(ref[idx .+ s]), sqrt.(mov[idx])
        da, db = a .- sum(a) / length(a), b .- sum(b) / length(b)
        den = sqrt(sum(abs2, da) * sum(abs2, db))
        den > 0 || continue
        r = sum(da .* db) / den
        r > best && ((best, best_s) = (r, s))
    end
    return best_s
end

_cmrxrecon_energy(a, dim) = vec(sum(abs2, a; dims = setdiff(1:ndims(a), dim)))

# Readout shift `dx` and phase-encode offset `dy` that put a separately acquired
# calibration array `c` (fewer phase-encode lines, possibly a shorter readout zero-padded
# to the same length) on the grid of the imaging k-space `k`: calibration sample `x` of
# line `j` belongs at readout sample `x + dx` of phase-encode step `j + dy`. Both are
# found by matching energy profiles, since the k-space centre carries the most energy in
# either scan: along the readout over all samples, along the phase-encode axis over the
# lines the imaging data acquired. Where a profile gives no answer, the calibration block
# is centered on that axis.
function _cmrxrecon_calib_alignment(k::AbstractArray, c::AbstractArray)
    ny, ncalib = size(k, 2), size(c, 2)
    ex_k, ex_c = _cmrxrecon_energy(k, 1), _cmrxrecon_energy(c, 1)
    ey_k, ey_c = _cmrxrecon_energy(k, 2), _cmrxrecon_energy(c, 2)
    dx = something(_cmrxrecon_profile_shift(ex_k, ex_c, trues(length(ex_k))), 0)
    dy = something(
        _cmrxrecon_profile_shift(ey_k, ey_c, ey_k .> 0),
        div(ny, 2) - div(ncalib, 2),
    )
    return dx, dy
end

# Frames of `k` ((nx, ny, nc, nz, nt)) that hold consecutive, non-overlapping
# phase-encode ranges of one k-space: in every slice, the line ranges of its non-empty
# frames follow one another along ky in frame order, and some slice has at least two
# non-empty frames. A cine or mapping series repeats the sampled range in every frame,
# so this pattern means the last axis is not the frame axis. Returns the ranges of the
# first slice with two non-empty frames, or `nothing` when the layout is not of this kind.
function _cmrxrecon_split_ky_ranges(k::AbstractArray)
    ndims(k) == 5 && size(k, 5) >= 2 || return nothing
    found = nothing
    for z in axes(k, 4)
        ranges = UnitRange{Int}[]
        for t in axes(k, 5)
            lines = findall(ky -> _cmrxrecon_nonzero_line(k, ky, z, t), axes(k, 2))
            isempty(lines) || push!(ranges, first(lines):last(lines))
        end
        all(i -> last(ranges[i]) < first(ranges[i + 1]), 1:(length(ranges) - 1)) || return nothing
        found === nothing && length(ranges) >= 2 && (found = ranges)
    end
    return found
end

# ── Builder + orchestration ─────────────────────────────────────────────────────

"""
    _cmrxrecon_to_ismrmrd(k, mask, dest; fov_x, fov_y, field_strength_T, calib_data) -> dest

Build a valid Cartesian ISMRMRD `.h5` at `dest` from a CMRxRecon k-space array `k`
(`(nx,ny,nc,nz,nt)`, or 4D for BlackBlood) and its `mask`. FOV kwargs (mm) and
field_strength_T come from the info-CSV annotation; when absent the matrix size is used
as a FOV placeholder (encoding/recon size still reflect the true matrix dimensions).

`calib_data` is the CMRxRecon-300 `Calib` array (same axes, fewer phase-encode lines).
When its lines are copies of imaging lines (`_cmrxrecon_calib_offset` finds the offset),
they are merged into the imaging grid: imaging profiles on calibration lines are flagged
`ACQ_IS_PARALLEL_CALIBRATION_AND_IMAGING` and only the calibration lines missing from the
imaging data are added, flagged `ACQ_IS_PARALLEL_CALIBRATION`. Otherwise the calibration
data is a separate scan: every calibration line is appended as an
`ACQ_IS_PARALLEL_CALIBRATION` profile of the imaging readout length, its samples moved
along the readout and its phase-encode steps chosen so that its k-space centre falls on
the imaging data's (`_cmrxrecon_calib_alignment`). A scan that is the same in every frame
is written once per slice, as contrast 0.

Throws an `ArgumentError` when the frames of `k` hold consecutive phase-encode ranges of
one k-space (`_cmrxrecon_split_ky_ranges`) instead of repeating the sampled range, as
no frame of such a file is an image on its own.
"""
function _cmrxrecon_to_ismrmrd(
        k::AbstractArray,
        mask::AbstractArray,
        dest::AbstractString;
        fov_x::Union{Float64, Nothing} = nothing,
        fov_y::Union{Float64, Nothing} = nothing,
        field_strength_T::Float64 = 3.0,
        calib_data::Union{AbstractArray, Nothing} = nothing,
    )
    k5 = _cmrxrecon_as5d(k)
    nx, ny, nc, nz, nt = size(k5)
    split = _cmrxrecon_split_ky_ranges(k5)
    split === nothing || throw(
        ArgumentError(
            "the $nt frames of this $(size(k5)) k-space hold consecutive phase-encode " *
                "ranges of one k-space (lines $(join(split, ", ")) in the first slice) " *
                "instead of repeating the sampled range: the file does not follow the " *
                "(kx, ky, coil, slice, frame) layout",
        ),
    )
    mb = _cmrxrecon_mask3(mask, nx, ny)
    nmt = size(mb, 3)
    (nmt == 1 || nmt == nt) || error("mask has $nmt frames, incompatible with k-space $nt frames")

    c5 = calib_data === nothing ? nothing : _cmrxrecon_as5d(calib_data)
    offset = c5 === nothing ? nothing : _cmrxrecon_calib_offset(k5, c5)
    if offset !== nothing
        profiles, counter = _cmrxrecon_profiles_with_calib(k5, mb, c5, offset, nx, ny, nc, nz, nt, nmt)
    else
        profiles, counter = _cmrxrecon_cartesian_profiles(k5, mb, nx, ny, nc, nz, nt, nmt)
    end

    if c5 !== nothing && offset === nothing
        # Calibration data that is not a copy of imaging lines: a separate acquisition that
        # shares the readout and coil axes and may carry a different number of
        # slices/frames, so its own dimensions drive the profiles. Readout (nx) and channels
        # (nc) must match for the profiles to combine into one coherent acquisition.
        ncx, ncalib, ncc, ncz, nct = size(c5)
        (ncx == nx && ncc == nc) || error(
            "calibration array $(size(c5)) is incompatible with k-space $(size(k5)): " *
                "readout (nx) and channel (nc) dimensions must match",
        )
        dx, dy = _cmrxrecon_calib_alignment(k5, c5)
        (0 <= dy && ncalib + dy <= ny) || error(
            "calibration lines 1:$ncalib at phase-encode offset $dy fall outside the $ny imaging lines",
        )
        # The mapping files repeat one reference scan for every weighting.
        if all(t -> (@view c5[:, :, :, :, t]) == (@view c5[:, :, :, :, 1]), 2:nct)
            nct = 1
        end
        c_aligned = zeros(eltype(c5), ncx, ncalib, ncc, ncz, nct)
        rows = max(1, 1 - dx):min(nx, nx - dx)
        c_aligned[rows .+ dx, :, :, :, :] .= @view c5[rows, :, :, :, 1:nct]
        calib_mb = _cmrxrecon_mask3(trues(ncx, ncalib), ncx, ncalib)
        c_profiles, _ = _cmrxrecon_cartesian_profiles(c_aligned, calib_mb, ncx, ny, ncc, ncz, nct, 1; ky_offset = dy, flags = MRIFiles.ACQ_IS_PARALLEL_CALIBRATION, start_counter = counter)
        append!(profiles, c_profiles)
    end

    fov = [
        fov_x !== nothing ? fov_x : Float64(nx),
        fov_y !== nothing ? fov_y : Float64(ny),
        Float64(nz),
    ]
    params = _ismrmrd_params(;
        nx = nx, ny = ny, nz = nz, nt = nt, nc = nc,
        enc_fov = fov, field_strength_T = field_strength_T,
    )
    return _write_ismrmrd(dest, params, profiles)
end

# Per-frame acquired-line mask derived from the data itself: a phase-encode line is
# "acquired" in a frame iff it carries any non-zero sample. CMRxRecon2024 FullSample data
# is genuinely fully sampled (every line non-zero → all-true mask), but CMRxRecon-300 `_ks`
# files are **undersampled** (regular k-t pattern, e.g. R≈3) zero-filled to the full matrix
# — deriving the mask from the zero pattern records the true sampling so the ISMRMRD is not
# mislabelled as fully sampled. Returns an (nx, ny, nt) Bool mask.
function _cmrxrecon_sampling_mask(k::AbstractArray)
    k5 = _cmrxrecon_as5d(k)
    nx, ny, _, _, nt = size(k5)
    mask = falses(nx, ny, nt)
    for t in 1:nt, ky in 1:ny
        any(!iszero, @view k5[:, ky, :, :, t]) && (@view(mask[:, ky, t]) .= true)
    end
    return mask
end

# Version of the `.mat` → ISMRMRD conversion, part of the converted file's name so that a
# converter change which alters the output is not hidden by files an older version cached.
const _CMRXRECON_ISMRMRD_VERSION = 4

# The paired `_calib.mat` of a CMRxRecon-300 entry, as an entry of its own to download.
function _cmrxrecon300_calib_entry(e::DatasetEntry)
    return DatasetEntry(;
        source = e.source,
        id = string(e.id, "_calib"),
        name = string(e.name, " (calibration)"),
        anatomy = e.anatomy,
        vendor = e.vendor,
        field_strength = e.field_strength,
        trajectory = e.trajectory,
        receiver_channels = e.receiver_channels,
        coil_data = e.coil_data,
        fully_sampled = true,
        acquisition_dim = e.acquisition_dim,
        approx_size_bytes = e.locator["calib_size"],
        url = e.url,
        locator = Dict{String, Any}(
            "path" => e.locator["calib_path"],
            "set" => get(e.locator, "set", nothing),
            "data_offset" => e.locator["calib_data_offset"],
            "size" => e.locator["calib_size"],
            "mat_file" => replace(e.locator["mat_file"], r"_ks\.mat$" => "_calib.mat"),
        ),
    )
end

# Resolve (building + caching if needed) the ISMRMRD `.h5` for a CMRxRecon entry. The
# converted file lives next to the cached `.mat` (same name, `__mrd_v<version>.h5`
# suffix). When `derive_mask` is true the acquired-line mask is read from the data's zero
# pattern (CMRxRecon-300, which is undersampled); otherwise an all-true mask is used
# (CMRxRecon2024 FullSample, which is genuinely fully sampled).
function _cmrxrecon_ismrmrd_path(e::DatasetEntry; derive_mask::Bool = false)
    dest = string(first(splitext(cache_path(e))), "__mrd_v", _CMRXRECON_ISMRMRD_VERSION, ".h5")
    calib_e = haskey(e.locator, "calib_data_offset") ? _cmrxrecon300_calib_entry(e) : nothing
    downloads = calib_e === nothing ? (cache_path(e),) : (cache_path(e), cache_path(calib_e))
    _conversion_is_current(dest, downloads...) && return dest

    d = load_mat(download_dataset(e))
    if calib_e !== nothing && !haskey(d, "Calib")
        calib_d = load_mat(download_dataset(calib_e))
        if haskey(calib_d, "Calib")
            d["Calib"] = calib_d["Calib"]
        end
    end

    k, calib_data = _cmrxrecon_kspace(d)
    mask = derive_mask ? _cmrxrecon_sampling_mask(k) : trues(size(k, 1), size(k, 2))
    fov_x = get(e.extra, "reconstruction_fov_mm", (nothing, nothing))[1]
    fov_y = get(e.extra, "reconstruction_fov_mm", (nothing, nothing))[2]
    fs = something(e.field_strength, 3.0)
    return _cmrxrecon_to_ismrmrd(k, mask, dest; fov_x = fov_x, fov_y = fov_y, field_strength_T = fs, calib_data = calib_data)
end
