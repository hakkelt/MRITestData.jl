# ISMRMRD files of catalog entries, and reading them with MRIFiles.
#
# Two defects of the providers' files are repaired:
# - MRIFiles reads `<waveformName>` as a number, and fails on the names in OCMR files ("ECG").
#   The `<waveformInformation>` blocks are left out of the header.
# - USC Speech files have no dwell time, see `_dwell_times`.

const _WAVEFORM_INFORMATION = r"<waveformInformation>.*?</waveformInformation>"s

# The parsed header of an ISMRMRD file. No profile has the slice -1, so that MRIFiles reads none.
_read_params(path::AbstractString) = RawAcquisitionData(ISMRMRDFile(path); slice = -1).params

# Plausible receiver dwell times, in microseconds: 0.1 µs is a 10 MHz receiver, 1 ms a 1 kHz
# one. A value derived from the header outside this range means the header was misread, not
# repaired, so it is discarded rather than written into the profiles.
const _DWELL_TIME_US_RANGE = (0.1, 1000.0)

# `trajectoryDescription` keys carrying the readout duration and the sampling interval, in
# the spellings this catalog has to read. `simplingTime_ns` is the USC Speech exporter's own
# spelling of "sampling time"; the `_ns` suffixes are wrong (see `_dwell_times`).
const _READ_TIME_KEYS = ("readTime_ns", "readTime_us", "readTime")
const _SAMPLING_TIME_KEYS = ("simplingTime_ns", "samplingTime_ns", "samplingTime_us", "samplingTime")

function _first_positive(d::AbstractDict, keys)
    for k in keys
        v = get(d, k, nothing)
        if v isa Real && v > 0
            return Float64(v)
        end
    end
    return nothing
end

# Dwell time in microseconds implied by the sequence's `trajectoryDescription`, or `nothing`
# when the description does not pin it down. The readout duration over the sample count is
# preferred: it is the definition of the dwell time, and it is consistent with the sampling
# interval the same block states.
function _header_dwell_time_us(params::AbstractDict, nsamples::Integer)
    desc = get(params, "trajectoryDescription", nothing)
    desc isa AbstractDict || return nothing
    read_time = _first_positive(desc, _READ_TIME_KEYS)
    sampling_time = _first_positive(desc, _SAMPLING_TIME_KEYS)
    dwell = (read_time === nothing || nsamples < 1) ? sampling_time : read_time / nsamples
    dwell === nothing && return nothing
    if read_time !== nothing && sampling_time !== nothing && !isapprox(dwell, sampling_time; rtol = 0.1)
        @warn "ISMRMRD trajectoryDescription is inconsistent: the readout duration over the " *
            "sample count gives a dwell time of $(dwell) µs, the stated sampling interval is " *
            "$(sampling_time) µs. Using the readout duration." maxlog = 1
    end
    lo, hi = _DWELL_TIME_US_RANGE
    return lo <= dwell <= hi ? Float32(dwell) : nothing
end

# Dwell times in µs for the profiles of a file, given those in its acquisition headers and the
# sample counts, or `nothing` when there is nothing to repair.
#
# `MRIBase.trajectory` builds the sample times of a profile as `0:dt:(nsamples - 1) * dt`, which
# throws `ArgumentError: range step cannot be zero` for a zero dwell time. Only non-Cartesian data
# is affected: the Cartesian branch does not look at the sample times.
#
# Every profile of the USC Speech files (GE/HeartVista exporter) has `sample_time_us = 0`, yet the
# `trajectoryDescription` of the sequence records the timing: `readTime_ns = 2520` and
# `simplingTime_ns = 4` for a 630-sample spiral readout. Both are microseconds in spite of the `_ns`
# suffix: the same block gives `repetitionTime_ns = 6004` where `<sequenceParameters><TR>` is
# 6.004 ms, and 630 samples in 2.52 µs would be a 250 MHz receiver. So the dwell time is
# 2520/630 = 4 µs, which the stated sampling interval confirms.
function _dwell_times(params::AbstractDict, times::AbstractArray{Float32}, nsamples::AbstractArray{<:Integer})
    any(iszero, times) || return nothing
    lowercase(get(params, "trajectory", "cartesian")) == "cartesian" && return nothing
    repaired = map(times, nsamples) do time, n
        iszero(time) ? something(_header_dwell_time_us(params, n), 0.0f0) : time
    end
    all(iszero, repaired[iszero.(times)]) || return repaired
    @warn "This ISMRMRD file records no dwell time (`sample_time_us = 0`) and its header does not " *
        "imply one, so the sample times stay zero. Building an `AcquisitionData` from it will fail " *
        "with \"range step cannot be zero\"; set `profile.head.sample_time_us` yourself to work " *
        "around it." maxlog = 1
    return nothing
end

# HDF5 type of one field of the acquisition headers. HDF5 leaves the other fields alone when a
# dataset is written with it.
function _with_head_field_type(f, name::AbstractString, ::Type{T}) where {T}
    head = HDF5.API.h5t_create(HDF5.API.H5T_COMPOUND, sizeof(T))
    type = HDF5.API.h5t_create(HDF5.API.H5T_COMPOUND, sizeof(T))
    try
        HDF5.API.h5t_insert(head, name, 0, HDF5.hdf5_type_id(T))
        HDF5.API.h5t_insert(type, "head", 0, head)
        return f(type)
    finally
        HDF5.API.h5t_close(head)
        HDF5.API.h5t_close(type)
    end
end

const _WHOLE_DATASET = (HDF5.API.H5S_ALL, HDF5.API.H5S_ALL, HDF5.API.H5P_DEFAULT)

function _read_head_field(data::HDF5.Dataset, name::AbstractString, ::Type{T}) where {T}
    values = Array{T}(undef, size(data))
    _with_head_field_type(type -> HDF5.API.h5d_read(data, type, _WHOLE_DATASET..., values), name, T)
    return values
end

_write_head_field(data::HDF5.Dataset, name::AbstractString, values::Array{T}) where {T} =
    _with_head_field_type(type -> HDF5.API.h5d_write(data, type, _WHOLE_DATASET..., values), name, T)

# Dwell times to write to the file at `path`, whose header MRIFiles can read, or `nothing`.
function _repaired_dwell_times(path::AbstractString)
    times, nsamples = HDF5.h5open(path) do h
        data = h["/dataset/data"]::HDF5.Dataset
        _read_head_field(data, "sample_time_us", Float32), _read_head_field(data, "number_of_samples", UInt16)
    end
    any(iszero, times) || return nothing
    return _dwell_times(_read_params(path), times, nsamples)
end

# Write a copy of the ISMRMRD file `original` without the defects to `dest`, and return the path
# of the file to use: `original` when it has none.
function _repair(original::AbstractString, dest::AbstractString)
    xml = (HDF5.h5open(h -> read(h["/dataset/xml"]::HDF5.Dataset), original)::Vector{String})[1]
    readable_header = !occursin(_WAVEFORM_INFORMATION, xml)
    times = readable_header ? _repaired_dwell_times(original) : nothing
    readable_header && times === nothing && return original

    return _write_file(dest) do tmp
        cp(original, tmp; follow_symlinks = true)
        chmod(tmp, 0o644)      # `cp` keeps the mode, and the original may be read-only
        if !readable_header
            HDF5.h5open(tmp, "r+") do h
                HDF5.delete_object(h, "/dataset/xml")
                h["/dataset/xml"] = [replace(xml, _WAVEFORM_INFORMATION => "")]
            end
            times = _repaired_dwell_times(tmp)
        end
        times === nothing ||
            HDF5.h5open(h -> _write_head_field(h["/dataset/data"]::HDF5.Dataset, "sample_time_us", times), tmp, "r+")
    end
end

"""
    ismrmrd_file(entry; dir=nothing, force=false, progress=true, max_bytes=nothing) -> String
    ismrmrd_file(entries; ntasks=$(_PARALLEL_FILES), kwargs...) -> Vector{String}

Path of an ISMRMRD file with the data of a dataset, or of each of several datasets. The original is
downloaded first if needed; the keywords are those of [`download_original`](@ref), and a failure among
several datasets is treated as described there.

Files in another format (CMRxRecon2024, CMRxRecon-300, M4Raw, fastMRI) are converted. Two defects
of ISMRMRD files are repaired in a copy: the description of the ECG waveforms in OCMR files, which
MRIFiles cannot read, and the missing dwell time of USC Speech files. The path of any other file is
that of the original. Files that were made are kept and used again.
"""
function ismrmrd_file(
        e::DatasetEntry; dir::Union{AbstractString, Nothing} = nothing, force::Bool = false,
        progress::Bool = true, max_bytes::Union{Integer, Nothing} = nothing,
    )
    made = force ? nothing : _stored_ismrmrd(e, dir)
    made === nothing || return made
    return _make_ismrmrd(e, download_original(e; dir, force, progress, max_bytes), dir)
end

function ismrmrd_file(
        entries::AbstractVector{DatasetEntry}; dir::Union{AbstractString, Nothing} = nothing, force::Bool = false, kwargs...,
    )
    made = [force ? nothing : _stored_ismrmrd(e, dir) for e in entries]
    plans = [
        m === nothing ? _missing_files(e, dir, force) : (m, Pair{String, FileLocation}[])
            for (e, m) in zip(entries, made)
    ]
    done = Set(m for m in made if m !== nothing)
    # One conversion at a time, because it holds the whole dataset in memory.
    conversion = ReentrantLock()
    return _batch(entries, plans; dir, kwargs...) do e, path
        path in done ? path : lock(() -> _make_ismrmrd(e, path, dir), conversion)
    end
end

function _make_ismrmrd(e::DatasetEntry, original::AbstractString, dir::Union{AbstractString, Nothing})
    dir === nothing && _require_download_path()
    dest = first(_places(e, dir)).made
    e.file_format === :ismrmrd && return _repair(original, dest)
    return _convert(Val(e.source), e, original, dest)
end

"""
    load_ismrmrd(path; slice=nothing, contrast=nothing, phase=nothing, repetition=nothing) -> RawAcquisitionData
    load_ismrmrd(entry; slice, contrast, phase, repetition, kwargs...) -> RawAcquisitionData

Read an ISMRMRD file into an `MRIBase.RawAcquisitionData`: the profiles, and the parsed XML header
in `params`.

`slice`, `contrast`, `phase` and `repetition` select which profiles are loaded. Each is a number, a
range or a collection, and counts from 0 as in the profile headers (`profile.head.idx`). The noise
scan is always loaded too, and so are the calibration lines of the selected slices if there are none
for the selection itself. A selection without any imaging profile throws.

Given a [`DatasetEntry`](@ref), this loads its
[`ismrmrd_file`](@ref), which also takes the other keywords, such as `dir`. The file at `path` is not
modified: if it has one of the defects described there, a temporary copy is repaired and read.

To reconstruct, hand the result to a reconstruction package such as Ristretto.jl — see the
"Reconstruction with Ristretto" section of the documentation.
"""
function load_ismrmrd(path::AbstractString; slice = nothing, contrast = nothing, phase = nothing, repetition = nothing)
    isfile(path) || throw(ArgumentError("there is no file $(path)"))
    open(io -> read(io, 8), path) == b"\x89HDF\r\n\x1a\n" && HDF5.h5open(h -> haskey(h, "dataset/xml") && haskey(h, "dataset/data"), path) ||
        throw(ArgumentError("$(path) is not an ISMRMRD file. `ismrmrd_file(entry)` converts the file of a catalog entry."))
    selection = filter(s -> last(s) !== nothing, Pair{Symbol, Any}[:slice => slice, :contrast => contrast, :phase => phase, :repetition => repetition])
    return mktempdir() do dir
        file = _repair(path, joinpath(dir, "repaired.h5"))
        RawAcquisitionData(_read_params(file), _read_profiles(file, selection))
    end
end

load_ismrmrd(e::DatasetEntry; slice = nothing, contrast = nothing, phase = nothing, repetition = nothing, kwargs...) =
    load_ismrmrd(ismrmrd_file(e; kwargs...); slice, contrast, phase, repetition)
