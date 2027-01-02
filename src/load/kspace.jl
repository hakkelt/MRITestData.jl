# Cartesian k-space as an array.

"""
    KSpace

Cartesian k-space on a regular grid, the result of [`load_kspace`](@ref).

- `data::Array{ComplexF32, 6}`: samples with the axes `(kx, ky, kz, coil, slice, frame)`, 0 where nothing
  was acquired. The center of k-space is at index `n ÷ 2 + 1` of the first three axes. The readout is
  along `kx`, with the oversampling that the scanner stored. `kz` has one element for 2D scans.
- `mask::BitArray{4}`: which lines `(ky, kz, slice, frame)` were acquired.
- `slices::Vector{Int}`: number of each slice in the file, counted from 0.
- `frames::Vector{@NamedTuple{contrast::Int, phase::Int, repetition::Int, set::Int}}`: counters of each frame, from 0. What
  they count depends on the source, e.g. `phase` is the cardiac phase in OCMR.
- `voxel_mm::NTuple{3, Float64}`: voxel size of the image that an inverse Fourier transform of the whole
  array gives. In a 2D scan the last number is the slice thickness.
- `calibration::Union{KSpace, Nothing}`: lines for calibrating the coil sensitivities, on the same grid.
  They can be a scan of their own, with another contrast than `data`.
- `noise::Matrix{ComplexF32}`: samples of the noise scan `(sample, coil)`, empty if there is none.
"""
struct KSpace
    data::Array{ComplexF32, 6}
    mask::BitArray{4}
    slices::Vector{Int}
    frames::Vector{@NamedTuple{contrast::Int, phase::Int, repetition::Int, set::Int}}
    voxel_mm::NTuple{3, Float64}
    calibration::Union{KSpace, Nothing}
    noise::Matrix{ComplexF32}
end

function Base.show(io::IO, k::KSpace)
    print(io, "KSpace(", join(("$(n) $(name)" for (n, name) in zip(size(k.data), ("kx", "ky", "kz", "coils", "slices", "frames"))), " × "))
    print(io, ", ", round(100 * count(k.mask) / max(length(k.mask), 1); digits = 1), "% of the lines")
    k.calibration === nothing || print(io, ", calibration")
    isempty(k.noise) || print(io, ", noise")
    return print(io, ")")
end

# Scans that are neither images nor noise nor calibration.
const _AUXILIARY_SCANS = MRIBase.ACQ_IS_NAVIGATION_DATA | MRIBase.ACQ_IS_PHASECORR_DATA | MRIBase.ACQ_IS_HPFEEDBACK_DATA |
    MRIBase.ACQ_IS_DUMMYSCAN_DATA | MRIBase.ACQ_IS_RTFEEDBACK_DATA | MRIBase.ACQ_IS_SURFACECOILCORRECTIONSCAN_DATA |
    MRIBase.ACQ_IS_PHASE_STABILIZATION_REFERENCE | MRIBase.ACQ_IS_PHASE_STABILIZATION

"""
    load_kspace(entry; slice, contrast, phase, repetition, kwargs...) -> KSpace
    load_kspace(path; slice, contrast, phase, repetition) -> KSpace
    load_kspace(raw::RawAcquisitionData) -> KSpace

The k-space of a Cartesian scan as an array, with the sampling mask, the calibration lines and the noise
scan, see [`KSpace`](@ref). The keywords are those of [`load_ismrmrd`](@ref). Averages of a line are
averaged.

```julia
k = load_kspace(dataset(:m4raw, "multicoil_train/2022061001_T101"); slice = 8)
k.data[:, :, 1, :, 1, 1]      # kx × ky × coil
```

Scans with another trajectory and spectroscopy data throw; use [`load_ismrmrd`](@ref) for them.
"""
load_kspace(source::Union{DatasetEntry, AbstractString}; kwargs...) = load_kspace(load_ismrmrd(source; kwargs...))

function load_kspace(raw::RawAcquisitionData)
    trajectory = lowercase(string(get(raw.params, "trajectory", "cartesian")))
    trajectory == "cartesian" ||
        throw(ArgumentError("`load_kspace` is for Cartesian data, and this scan is $(trajectory). Use `load_ismrmrd`."))
    encoded = Int.(raw.params["encodedSize"])
    maximum(encoded) > 2 || throw(ArgumentError("this is spectroscopy data, without an image to encode. Use `load_ismrmrd`."))

    calibration, both = MRIBase.ACQ_IS_PARALLEL_CALIBRATION, MRIBase.ACQ_IS_PARALLEL_CALIBRATION_AND_IMAGING
    noise = MRIBase.ACQ_IS_NOISE_MEASUREMENT
    select(f) = filter(p -> !isempty(p.data) && f(p.head.flags), raw.profiles)
    imaging = select(flags -> !_has_flag(flags, calibration | noise | _AUXILIARY_SCANS))
    isempty(imaging) && throw(ArgumentError("there are no imaging profiles"))
    grid = _kspace_grid(raw.params, imaging)
    lines = select(flags -> _has_flag(flags, calibration | both) && !_has_flag(flags, noise | _AUXILIARY_SCANS))
    noise_lines = [p.data for p in select(flags -> _has_flag(flags, noise))]
    return _grid_profiles(
        imaging, grid;
        calibration = isempty(lines) ? nothing : _grid_profiles(lines, grid),
        noise = isempty(noise_lines) ? Matrix{ComplexF32}(undef, 0, 0) : reduce(vcat, noise_lines),
    )
end

# Index of the center of k-space within a readout, from 0. Some scanners leave it 0.
_readout_center(p::Profile) = iszero(p.head.center_sample) ? size(p.data, 1) ÷ 2 : Int(p.head.center_sample)

# Size of the grid, the shift from encoding steps to indexes, and the voxel size.
function _kspace_grid(params::AbstractDict, imaging::Vector{Profile})
    nx, ny, nz = Int.(params["encodedSize"])
    fov = Float64.(params["encodedFOV"])
    is_3d = !allequal(p.head.idx.kspace_encode_step_2 for p in imaging)
    dz = fov[3] / max(nz, 1)
    is_3d || (nz = 1)
    center(name, n) = (limit = get(params, name, nothing); limit === nothing ? n ÷ 2 : Int(limit.center))
    shift_y = ny ÷ 2 + 1 - center("enc_lim_kspace_encoding_step_1", ny)
    shift_z = is_3d ? nz ÷ 2 + 1 - center("enc_lim_kspace_encoding_step_2", nz) : 1 - Int(first(imaging).head.idx.kspace_encode_step_2)
    return (; size = (nx, ny, nz), shift = (shift_y, shift_z), voxel_mm = (fov[1] / nx, fov[2] / ny, dz))
end

function _grid_profiles(profiles::Vector{Profile}, grid; calibration = nothing, noise = Matrix{ComplexF32}(undef, 0, 0))
    nx, ny, nz = grid.size
    frame(p) = (i = p.head.idx; (; contrast = Int(i.contrast), phase = Int(i.phase), repetition = Int(i.repetition), set = Int(i.set)))
    slices = sort!(unique(Int(p.head.idx.slice) for p in profiles))
    frames = sort!(unique(frame(p) for p in profiles))
    slice_index = Dict(s => i for (i, s) in pairs(slices))
    frame_index = Dict(f => i for (i, f) in pairs(frames))
    ncoils = size(first(profiles).data, 2)

    data = zeros(ComplexF32, nx, ny, nz, ncoils, length(slices), length(frames))
    repeats = zeros(Int, ny, nz, length(slices), length(frames))
    for p in profiles
        size(p.data, 2) == ncoils || throw(ArgumentError("the profiles have $(ncoils) and $(size(p.data, 2)) coils"))
        iy = Int(p.head.idx.kspace_encode_step_1) + grid.shift[1]
        iz = Int(p.head.idx.kspace_encode_step_2) + grid.shift[2]
        iy in 1:ny && iz in 1:nz || throw(
            ArgumentError("the phase-encoding step ($(iy - grid.shift[1]), $(iz - grid.shift[2])) is outside of the encoded matrix $(grid.size)"),
        )
        samples = _has_flag(p.head.flags, MRIBase.ACQ_IS_REVERSE) ? reverse(p.data; dims = 1) : p.data
        # Samples beyond the grid are dropped, which can only be the ends of an asymmetric readout.
        shift_x = nx ÷ 2 - _readout_center(p)
        kept = max(1, 1 - shift_x):min(size(samples, 1), nx - shift_x)
        s, f = slice_index[Int(p.head.idx.slice)], frame_index[frame(p)]
        @views data[kept .+ shift_x, iy, iz, :, s, f] .+= samples[kept, :]
        repeats[iy, iz, s, f] += 1
    end
    for i in CartesianIndices(repeats)
        n = repeats[i]
        n > 1 && (@views(data[:, i[1], i[2], :, i[3], i[4]]) ./= n)
    end
    return KSpace(data, repeats .> 0, slices, frames, grid.voxel_mm, calibration, noise)
end
