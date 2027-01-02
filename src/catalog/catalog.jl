# Source-specific metadata of an entry. Immutable, because entries are shared between queries.
const ExtraMetadata = Base.ImmutableDict{String, String}

"""
    DatasetEntry

Description of one downloadable MRI dataset, as returned by [`find_datasets`](@ref) and
[`dataset`](@ref). Pass it to [`load_ismrmrd`](@ref), [`ismrmrd_file`](@ref) or
[`download_original`](@ref).

Every field except `source`, `id`, `name`, `file_format` and `location` is `nothing` if the source
does not state the value. Names, values and units follow DICOM where it has the concept; the
[Taxonomy](@ref) page has the details. [`allowed_values`](@ref) lists the values of the fields of
type `Symbol`, except `source` and `vendor`.

Entries come from the catalog. The constructor and the type `FileLocation` are internal.

# Fields
## Identity
- `source::Symbol`: name of the [`Source`](@ref).
- `id::String`: identifier within the source (UUID of mridata.org, file name of OCMR, …).
- `name::String`: label for people.

## Subject
- `subject_id::String`
- `cohort::Symbol`: e.g. `:volunteer`.
- `split::Symbol`: e.g. `:train`.
- `repetition::Int`: number of this scan among repeated scans.

## System
- `vendor::Symbol`: e.g. `:siemens`, `:ge`.
- `scanner_model::String`: without the vendor, e.g. `"MAGNETOM Sola"`.
- `institution::String`
- `field_strength::Float64`: nominal value in tesla, e.g. 3.0.
- `measured_field_strength::Float64`: value reported by the scanner, e.g. 2.89362, where it
  differs from the nominal one.
- `receiver_channels::Int`: number of channels in the file.
- `coil_data::Symbol`: `:original` for the channels of the coil, `:derived` for channels computed from
  them.

## What was imaged
- `anatomy::Symbol`: e.g. `:knee`.
- `contrast::Symbol`: e.g. `:t1`.
- `orientation::Symbol`: e.g. `:axial`.
- `protocol_name::String`: as named at the scanner, or the task of the subject.
- `sequence::String`: spelled out, e.g. `"turbo spin echo"`.
- `echo_type::Symbol`: e.g. `:spin`.
- `quantitative::Bool`: whether the scan is for a parameter map (T1, T2).
- `repetition_time_ms::Float64`, `echo_time_ms::Float64` (the first echo), `flip_angle_deg::Float64`

## Geometry
- `acquisition_dim::Int`: 2 or 3 for 2D or 3D encoding, 1 for a line.
- `num_slices::Int`: slices, or partitions of a 3D scan.
- `num_frames::Int`: cardiac phases, or images of a parameter mapping series.
- `matrix_size::NTuple{2, Int}`: readout and phase encoding size of the acquired matrix.
- `fov_mm::NTuple{2, Float64}`: in-plane field of view.
- `slice_thickness_mm::Float64`: of a slice or partition.

## Sampling
- `trajectory::Symbol`: e.g. `:radial`.
- `fully_sampled::Bool`
- `acceleration::Float64`: fully sampled lines over acquired lines.
- `undersampling_pattern::Symbol`: e.g. `:vista`.
- `partial_fourier::Bool`: whether part of k-space is left out on one side.
- `has_acs::Bool`: whether there are fully sampled lines for coil calibration.

## Preparation
- `cardiac_sync::Symbol`: e.g. `:retrospective`, or `:none`.
- `phase_contrast::Bool`, `blood_signal_nulling::Bool`, `contrast_agent::Bool`

## File
- `file_format::Symbol`: `:ismrmrd`, `:fastmri_h5` or `:matlab_v73`.
- `size_bytes::Int`: size of the file.
- `location::FileLocation`: where the file can be downloaded from.
- `calibration::FileLocation`: a second file with separately acquired calibration lines.

## Other
- `extra`: dictionary of strings with metadata that only this source has; see
  [`Source`](@ref).
"""
struct DatasetEntry
    source::Symbol
    id::String
    name::String

    subject_id::Union{String, Nothing}
    cohort::Union{Symbol, Nothing}
    split::Union{Symbol, Nothing}
    repetition::Union{Int, Nothing}

    vendor::Union{Symbol, Nothing}
    scanner_model::Union{String, Nothing}
    institution::Union{String, Nothing}
    field_strength::Union{Float64, Nothing}
    measured_field_strength::Union{Float64, Nothing}
    receiver_channels::Union{Int, Nothing}
    coil_data::Union{Symbol, Nothing}

    anatomy::Union{Symbol, Nothing}
    contrast::Union{Symbol, Nothing}
    orientation::Union{Symbol, Nothing}
    protocol_name::Union{String, Nothing}
    sequence::Union{String, Nothing}
    echo_type::Union{Symbol, Nothing}
    quantitative::Union{Bool, Nothing}
    repetition_time_ms::Union{Float64, Nothing}
    echo_time_ms::Union{Float64, Nothing}
    flip_angle_deg::Union{Float64, Nothing}

    acquisition_dim::Union{Int, Nothing}
    num_slices::Union{Int, Nothing}
    num_frames::Union{Int, Nothing}
    matrix_size::Union{NTuple{2, Int}, Nothing}
    fov_mm::Union{NTuple{2, Float64}, Nothing}
    slice_thickness_mm::Union{Float64, Nothing}

    trajectory::Union{Symbol, Nothing}
    fully_sampled::Union{Bool, Nothing}
    acceleration::Union{Float64, Nothing}
    undersampling_pattern::Union{Symbol, Nothing}
    partial_fourier::Union{Bool, Nothing}
    has_acs::Union{Bool, Nothing}

    cardiac_sync::Union{Symbol, Nothing}
    phase_contrast::Union{Bool, Nothing}
    blood_signal_nulling::Union{Bool, Nothing}
    contrast_agent::Union{Bool, Nothing}

    file_format::Symbol
    size_bytes::Union{Int, Nothing}
    location::FileLocation
    calibration::Union{FileLocation, Nothing}

    extra::ExtraMetadata

    function DatasetEntry(;
            source, id, name, location,
            subject_id = nothing, cohort = nothing, split = nothing, repetition = nothing,
            vendor = nothing, scanner_model = nothing, institution = nothing, field_strength = nothing,
            measured_field_strength = nothing, receiver_channels = nothing, coil_data = nothing,
            anatomy = nothing, contrast = nothing, orientation = nothing, protocol_name = nothing,
            sequence = nothing, echo_type = nothing, quantitative = nothing,
            repetition_time_ms = nothing, echo_time_ms = nothing, flip_angle_deg = nothing,
            acquisition_dim = nothing, num_slices = nothing, num_frames = nothing,
            matrix_size = nothing, fov_mm = nothing, slice_thickness_mm = nothing,
            trajectory = nothing, fully_sampled = nothing, acceleration = nothing,
            undersampling_pattern = nothing, partial_fourier = nothing, has_acs = nothing,
            cardiac_sync = nothing, phase_contrast = nothing, blood_signal_nulling = nothing,
            contrast_agent = nothing,
            file_format = :ismrmrd, size_bytes = location.size, calibration = nothing, extra = (),
        )
        for (field, value) in (
                :cohort => cohort, :split => split, :coil_data => coil_data, :anatomy => anatomy,
                :contrast => contrast, :orientation => orientation, :echo_type => echo_type,
                :acquisition_dim => acquisition_dim, :trajectory => trajectory,
                :undersampling_pattern => undersampling_pattern, :cardiac_sync => cardiac_sync,
                :file_format => file_format,
            )
            vocabulary = _VOCABULARIES[field]
            value === nothing || value in vocabulary ||
                throw(ArgumentError("dataset $(id): $(field) = $(repr(value)) is not one of $(vocabulary)"))
        end
        location.size === nothing || size_bytes == location.size ||
            throw(ArgumentError("dataset $(id): size_bytes = $(size_bytes), but the location says $(location.size)"))
        return new(
            source, id, name, subject_id, cohort, split, repetition,
            vendor, scanner_model, institution, field_strength, measured_field_strength,
            receiver_channels, coil_data,
            anatomy, contrast, orientation, protocol_name, sequence, echo_type, quantitative,
            repetition_time_ms, echo_time_ms, flip_angle_deg,
            acquisition_dim, num_slices, num_frames, matrix_size, fov_mm, slice_thickness_mm,
            trajectory, fully_sampled, acceleration, undersampling_pattern, partial_fourier, has_acs,
            cardiac_sync, phase_contrast, blood_signal_nulling, contrast_agent,
            file_format, size_bytes, location, calibration,
            foldl(Base.ImmutableDict, extra; init = ExtraMetadata()),
        )
    end
end

function Base.show(io::IO, e::DatasetEntry)
    print(io, "DatasetEntry(", e.source, ":", e.id, ", ", repr(e.name))
    for value in (e.anatomy, e.contrast, e.trajectory)
        value === nothing || print(io, ", ", value)
    end
    e.field_strength === nothing || print(io, ", ", e.field_strength, "T")
    return print(io, ")")
end

# A copy of `e` with some fields replaced.
function _with(e::DatasetEntry; changes...)
    fields = NamedTuple(f => getfield(e, f) for f in fieldnames(DatasetEntry))
    return DatasetEntry(; fields..., changes...)
end

"""
    dataset(source::Symbol, id::AbstractString; offline=false) -> DatasetEntry

The dataset of `source` with the given `id`. Throws if there is none.

```julia
dataset(:mridata, "52c2fd53-d233-4444-8bfd-7c454240d314")
```
"""
function dataset(source::Symbol, id::AbstractString; offline::Bool = false)
    s = _source(source)
    entries = _catalog_entries(s; offline)
    i = findfirst(e -> e.id == id, entries)
    i === nothing || return entries[i]
    hint = s.updated ? "; if it is new, `refresh_catalog()` fetches the latest list" : ""
    throw(ArgumentError("$(source) has no dataset with the id $(repr(id))$(hint)"))
end
