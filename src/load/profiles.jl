# Read selected profiles of an ISMRMRD file.
#
# MRIFiles reads one profile per call of HDF5 and selects by slice, repetition and contrast only, which
# drops the noise and calibration scans. It still parses the header of the file here.

# The part of an acquisition header that profiles are selected by, as HDF5 writes it to memory.
struct _ProfileKey
    flags::UInt64
    slice::UInt16
    contrast::UInt16
    phase::UInt16
    repetition::UInt16
end

function _read_profile_keys(data::HDF5.Dataset)
    API = HDF5.API
    idx = API.h5t_create(API.H5T_COMPOUND, 8)
    head = API.h5t_create(API.H5T_COMPOUND, sizeof(_ProfileKey))
    type = API.h5t_create(API.H5T_COMPOUND, sizeof(_ProfileKey))
    try
        for (i, name) in enumerate(("slice", "contrast", "phase", "repetition"))
            API.h5t_insert(idx, name, 2 * (i - 1), HDF5.hdf5_type_id(UInt16))
        end
        API.h5t_insert(head, "flags", 0, HDF5.hdf5_type_id(UInt64))
        API.h5t_insert(head, "idx", fieldoffset(_ProfileKey, 2), idx)
        API.h5t_insert(type, "head", 0, head)
        keys = Array{_ProfileKey}(undef, size(data))
        API.h5d_read(data, type, _WHOLE_DATASET..., keys)
        return vec(keys)
    finally
        foreach(API.h5t_close, (idx, head, type))
    end
end

_has_flag(flags::UInt64, mask::UInt64) = flags & mask != 0

# Convert what HDF5.jl reads for a header to the types of MRIBase.
_from_hdf5(::Type{T}, x) where {T <: Number} = T(x)
_from_hdf5(::Type{T}, x) where {T <: Tuple} = T(x[i] for i in 1:fieldcount(T))
_from_hdf5(::Type{T}, x) where {T} = T((_from_hdf5(fieldtype(T, name), getproperty(x, name)) for name in fieldnames(T))...)

function _profile(x)
    head = _from_hdf5(AcquisitionHeader, x.head)
    dims = Int(head.trajectory_dimensions)
    traj = dims == 0 ? Matrix{Float32}(undef, 0, 0) : Matrix{Float32}(reshape(x.traj, dims, :))
    channels = Int(head.active_channels)
    data = isempty(x.data) ? Matrix{ComplexF32}(undef, 0, 0) :
        Matrix{ComplexF32}(reshape(reinterpret(ComplexF32, x.data), :, channels))
    return Profile(head, traj, data)
end

# How many profiles one call of HDF5 reads at most.
const _PROFILE_BLOCK = 256

# The profiles that match `selection`, pairs of a counter and the values to load, and the noise and
# calibration scans that belong to them.
function _read_profiles(path::AbstractString, selection)::Vector{Profile}
    return HDF5.h5open(path) do h
        data = h["/dataset/data"]::HDF5.Dataset
        keys = _read_profile_keys(data)
        chosen = _select_profiles(keys, selection)
        profiles = Profile[]
        sizehint!(profiles, count(chosen))
        # The dataset has one or two dimensions, depending on the program that wrote the file.
        rest = ntuple(Returns(1), ndims(data) - 1)
        first_dim = ndims(data) == 2 && size(data, 1) == 1 ? 2 : 1
        i = 1
        while i <= length(keys)
            chosen[i] || (i += 1; continue)
            last_i = i
            while last_i < length(keys) && chosen[last_i + 1] && last_i - i + 1 < _PROFILE_BLOCK
                last_i += 1
            end
            block = first_dim == 2 ? data[1, i:last_i] : data[i:last_i, rest...]
            append!(profiles, Iterators.map(_profile, vec(block)))
            i = last_i + 1
        end
        return profiles
    end
end

function _select_profiles(keys::Vector{_ProfileKey}, selection)
    matches(key, counters) = all(((name, values),) -> getfield(key, name) in values, counters)
    is_noise(key) = _has_flag(key.flags, MRIBase.ACQ_IS_NOISE_MEASUREMENT)
    is_calibration(key) = _has_flag(key.flags, MRIBase.ACQ_IS_PARALLEL_CALIBRATION) && !is_noise(key)
    isempty(selection) && return trues(length(keys))

    imaging = filter(key -> !is_noise(key) && !is_calibration(key), keys)
    if !any(key -> matches(key, selection), imaging)
        requested = join(("$(name) = $(values)" for (name, values) in selection), ", ")
        available = join(
            ("$(name) in $(join(extrema(key -> Int(getfield(key, name)), imaging), ":"))" for (name, _) in selection if !isempty(imaging)), ", "
        )
        throw(ArgumentError("no imaging profile has $(requested). The counters start at 0, and the file has $(available)."))
    end

    # A separate calibration scan has counters of its own, except for the slice.
    calibration = any(key -> is_calibration(key) && matches(key, selection), keys) ? selection :
        filter(s -> first(s) === :slice, selection)
    return BitVector(is_noise(key) || matches(key, is_calibration(key) ? calibration : selection) for key in keys)
end
