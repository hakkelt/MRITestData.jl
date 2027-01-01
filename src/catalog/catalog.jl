# Source-specific metadata of an entry. Immutable, because entries are shared between queries.
const ExtraMetadata = Base.ImmutableDict{String, String}

"""
    DatasetEntry

Description of one downloadable MRI dataset, as returned by [`query`](@ref) and
[`dataset`](@ref). Pass it to [`load_ismrmrd`](@ref), [`ismrmrd_file`](@ref) or
[`download_original`](@ref).

Every field except `source`, `id`, `name`, `file_format` and `location` is `nothing` if the source
does not state the value. Names, values and units follow DICOM where it has the concept; the
[Taxonomy](@ref) page has the details.

# Fields
## Identity
- `source::AbstractSource`: the repository that hosts the file.
- `id::String`: identifier within the source (UUID of mridata.org, file name of OCMR, …).
- `name::String`: label for people.

## Subject
- `subject_id::String`
- `cohort::Symbol`: one of [`COHORTS`](@ref).
- `split::Symbol`: one of [`SPLITS`](@ref).
- `repetition::Int`: number of this scan among repeated scans.

## System
- `vendor::Symbol`: e.g. `:siemens`, `:ge`.
- `scanner_model::String`: without the vendor, e.g. `"MAGNETOM Sola"`.
- `institution::String`
- `field_strength::Float64`: nominal value in tesla, e.g. 3.0.
- `measured_field_strength::Float64`: value reported by the scanner, e.g. 2.89362, where it
  differs from the nominal one.
- `receiver_channels::Int`: number of channels in the file.
- `coil_data::Symbol`: one of [`COIL_DATA`](@ref).

## What was imaged
- `anatomy::Symbol`: one of [`ANATOMIES`](@ref).
- `contrast::Symbol`: one of [`CONTRASTS`](@ref).
- `orientation::Symbol`: one of [`ORIENTATIONS`](@ref).
- `protocol_name::String`: as named at the scanner, or the task of the subject.
- `sequence::String`: spelled out, e.g. `"turbo spin echo"`.
- `echo_type::Symbol`: one of [`ECHO_TYPES`](@ref).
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
- `trajectory::Symbol`: one of [`TRAJECTORIES`](@ref).
- `fully_sampled::Bool`
- `acceleration::Float64`: fully sampled lines over acquired lines.
- `undersampling_pattern::Symbol`: one of [`UNDERSAMPLING_PATTERNS`](@ref).
- `partial_fourier::Bool`: whether part of k-space is left out on one side.
- `has_acs::Bool`: whether there are fully sampled lines for coil calibration.

## Preparation
- `cardiac_sync::Symbol`: one of [`CARDIAC_SYNC`](@ref).
- `phase_contrast::Bool`, `blood_signal_nulling::Bool`, `contrast_agent::Bool`

## File
- `file_format::Symbol`: `:ismrmrd`, `:fastmri_h5` or `:matlab_v73`.
- `size_bytes::Int`: size of the file.
- `location::FileLocation`: where the file can be downloaded from.
- `calibration::FileLocation`: a second file with separately acquired calibration lines.

## Other
- `extra`: dictionary of strings with metadata that only this source has; see
  [`extra_schema`](@ref).
"""
struct DatasetEntry
    source::AbstractSource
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
        for (field, value, vocabulary) in (
                (:cohort, cohort, COHORTS), (:split, split, SPLITS), (:coil_data, coil_data, COIL_DATA),
                (:anatomy, anatomy, ANATOMIES), (:contrast, contrast, CONTRASTS),
                (:orientation, orientation, ORIENTATIONS), (:echo_type, echo_type, ECHO_TYPES),
                (:acquisition_dim, acquisition_dim, (1, 2, 3)), (:trajectory, trajectory, TRAJECTORIES),
                (:undersampling_pattern, undersampling_pattern, UNDERSAMPLING_PATTERNS),
                (:cardiac_sync, cardiac_sync, CARDIAC_SYNC), (:file_format, file_format, FILE_FORMATS),
            )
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
    print(io, "DatasetEntry(", source_name(e.source), ":", e.id, ", ", repr(e.name))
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

# Scanners report the exact field of the magnet (2.89362 T, 1.494 T), which a filter such as
# `field_strength = 3.0` would miss.
function _nominal_field_strength(tesla::Real)::Float64
    for nominal in (1.5, 3.0, 7.0)
        isapprox(tesla, nominal; rtol = 0.05) && return nominal
    end
    return Float64(tesla)
end

# The fields `field_strength` and `measured_field_strength` for the value of a scanner.
_field_strengths(::Nothing) = (; field_strength = nothing, measured_field_strength = nothing)
function _field_strengths(tesla::Real)
    nominal = _nominal_field_strength(tesla)
    return (; field_strength = nominal, measured_field_strength = nominal == tesla ? nothing : Float64(tesla))
end

"""
    _filter_hit(value, filter) -> Bool

Test one field `value` against one `filter`, the shared predicate behind
`_matches` (named [`DatasetEntry`](@ref) fields) and `_matches_extra`
(source-specific `extra` keys). A `filter` of `missing` means "no filter" and always
matches; otherwise it is a predicate, a collection to test membership in, or a value to
compare with `==`.
"""
function _filter_hit(value, filter)::Bool
    filter === missing && return true
    filter isa Function && return filter(value)::Bool
    (filter isa AbstractVector || filter isa Tuple || filter isa AbstractSet) &&
        return value in filter
    return value == filter
end

"""
    _matches(e::DatasetEntry, filters::AbstractDict{Symbol}) -> Bool
    _matches(e::DatasetEntry; filters...) -> Bool

Test whether `e` satisfies every `filter`. Each filter key is a field name of
[`DatasetEntry`](@ref); the value may be:

- a scalar — matched by `==`,
- a vector/tuple/set — matched by membership (`in`),
- a predicate function — matched by calling it on the field value,
- `missing` — no filter; matches everything.

Note that `nothing` is a *value*, not a wildcard: `fully_sampled = nothing` selects the
entries whose sampling status is unknown. Use `missing` (or omit the key) to not filter on
a field at all.

The `AbstractDict` form exists because [`query`](@ref) builds its filters at run time;
splatting that dictionary back into keyword arguments would rebuild the keyword tuple for
every candidate entry.
"""
function _matches(e::DatasetEntry, filters::AbstractDict{Symbol})
    for (k, v) in filters
        _filter_hit(getfield(e, k), v) || return false
    end
    return true
end

function _matches(e::DatasetEntry; kwargs...)
    for (k, v) in kwargs
        _filter_hit(getfield(e, k), v) || return false
    end
    return true
end

"""
    list_datasets(source::AbstractSource; filters...) -> Vector{DatasetEntry}

Return the catalog entries for `source`, optionally narrowed by keyword `filters`
(see `_matches`). The catalog is read from a committed metadata file, so
this works offline.

A filter value of `missing` (or an omitted key) does not filter; `nothing` matches entries
whose field is unset, so `fully_sampled = nothing` finds the ones with unknown sampling.

# Examples
```julia
list_datasets(MRIDATA; anatomy = :knee, fully_sampled = true)
list_datasets(OCMR_SOURCE; field_strength = (1.5, 3.0))
list_datasets(MRIDATA; receiver_channels = c -> c !== nothing && c >= 8)
list_datasets(FASTMRI; receiver_channels = nothing)          # coil count not recorded
```
"""
function list_datasets(source::AbstractSource; offline::Bool = false, kwargs...)
    all_entries = _catalog_entries(source; offline = offline)
    # `_catalog_entries` may hand back a memoised vector shared with other callers, so an
    # unfiltered listing still needs its own copy — but not a per-entry predicate call.
    isempty(kwargs) && return copy(all_entries)
    return filter(e -> _matches(e; kwargs...), all_entries)
end

"""
    dataset(source::AbstractSource, id::AbstractString; offline=false) -> DatasetEntry

The dataset of `source` with the given `id`. Throws if there is none.
"""
function dataset(source::AbstractSource, id::AbstractString; offline::Bool = false)
    entries = _catalog_entries(source; offline)
    i = findfirst(e -> e.id == id, entries)
    i === nothing || return entries[i]
    hint = _is_static_index(source) ? "" : "; if it is new, `refresh_index()` fetches the latest list"
    throw(ArgumentError("$(source_name(source)) has no dataset with the id $(repr(id))$(hint)"))
end

# Entries of a source. Defined per source.
function _catalog_entries end

# ── Shared offset-map CSV cell readers ────────────────────────────────────────────
# The map-backed sources read `readdlm`-parsed rows whose cells arrive as Int, Float64 or
# SubString depending on the column. A missing column index (0, from `get(col, key, 0)`)
# means the column is absent.

# Read a numeric cell as Int; `nothing` when the column is absent or unparseable.
function _csv_cell_int(row, col, key)
    idx = get(col, key, 0)
    idx == 0 && return nothing
    v = row[idx]
    v isa Integer && return Int(v)
    v isa Real && return round(Int, v)
    return tryparse(Int, strip(String(v)))
end

# Read a numeric cell as Float64; `nothing` when the column is absent or unparseable.
function _csv_cell_float(row, col, key)
    idx = get(col, key, 0)
    idx == 0 && return nothing
    v = row[idx]
    v isa Real && return Float64(v)
    s = strip(v isa AbstractString ? String(v) : string(v))
    isempty(s) && return nothing
    return tryparse(Float64, s)
end

# Read a string cell; `""` when the column is absent or empty.
function _csv_cell_str(row, col, key)
    idx = get(col, key, 0)
    idx == 0 && return ""
    v = row[idx]
    return strip(v isa AbstractString ? String(v) : string(v))
end

# Store `value` under `key` unless it is unknown.
_put_optional!(dict::AbstractDict, key::AbstractString, value) =
    (value === nothing || value == "") ? dict : (dict[key] = value; dict)

# Parse an offset-map CSV into `(data, col)` where `col` maps header name → column index.
# Returns `nothing` if the file is missing or lacks the mandatory `key_column`.
function _read_offset_map(path::AbstractString; key_column::AbstractString = "path")
    isfile(path) || return nothing
    data, header = readdlm(path, ','; header = true)
    col = Dict(strip(String(h)) => i for (i, h) in enumerate(vec(header)))
    haskey(col, key_column) || return nothing
    return data, col
end

# Location of the ZIP archive member in an offset-map row, or `nothing` when a coordinate is
# missing. `start_off` to `end_off` covers the local file header of the member (`lfh_size` bytes)
# and its data. In an archive that is stored in parts of `part_size` bytes, both are counted from
# the start of the parts `start_frag` and `end_frag`.
function _zip_location(row, col, access::Access, address::AbstractString; part_size::Int = 0)
    cell(key) = _csv_cell_int(row, col, key)
    first_byte, last_byte, header = cell("start_off"), cell("end_off"), cell("lfh_size")
    size, method = cell("uncompressed_size"), cell("compression")
    any(isnothing, (first_byte, last_byte, header, size, method)) && return nothing
    method in (0, 8) || error("unsupported ZIP compression method $(method) in $(address)")
    first_byte += part_size * something(cell("start_frag"), 0)
    last_byte += part_size * something(cell("end_frag"), 0)
    offset = first_byte + header
    return FileLocation(
        address; access, packing = ZIP_MEMBER, offset, stored_bytes = last_byte + 1 - offset,
        deflated = method == 8, size,
    )
end

# `list_datasets` and `query` re-read the index on every call, and the committed maps are
# large (fastMRI ships ~10k rows), so memoise the parsed entries. The key carries mtime and
# size, so a refreshed or hand-edited index invalidates the memo on its own. Entries are
# immutable, so handing the same vector to several callers is safe.
const _INDEX_ENTRY_CACHE = Dict{Tuple{String, Float64, Int}, Vector{DatasetEntry}}()

function _cached_index_entries(path::AbstractString, parse)::Vector{DatasetEntry}
    isfile(path) || return DatasetEntry[]
    key = (String(path), mtime(path), filesize(path))
    hit = get(_INDEX_ENTRY_CACHE, key, nothing)
    hit === nothing || return hit
    entries = parse(path)::Vector{DatasetEntry}
    _INDEX_ENTRY_CACHE[key] = entries
    return entries
end

# ── Shared per-source derivation helpers (see docs/src/taxonomy.md) ──────────────

"""
    _normalize_split(s) -> Union{Symbol,Nothing}

Map a source's own split/set vocabulary (`"train"`, `"multicoil_train"`, `"TrainingSet"`,
`"validation"`, `"DemoData"`, `"gre"`, ...) onto [`SPLITS`](@ref). `nothing` when `s` is
empty or unrecognised (never silently guessed).
"""
function _normalize_split(s::AbstractString)
    t = lowercase(strip(s))
    isempty(t) && return nothing
    occursin("train", t) && return :train
    occursin("val", t) && return :val
    occursin("test", t) && return :test
    occursin("demo", t) && return :demo
    return nothing
end
_normalize_split(::Nothing) = nothing

# The per-series decoded fields a CMRxRecon(-300) file stem or `modality` string implies.
# `nothing` in any slot means "leave the DatasetEntry field at its default" — this table
# only ever asserts what the challenge protocol actually documents.
const _CARDIAC_SERIES = Dict{String, NamedTuple}(
    "cine_lax" => (
        contrast = :mixed, orientation = :long_axis,
        sequence = "balanced steady-state free precession",
        quantitative = false, cardiac_sync = :retrospective,
        phase_contrast = false, blood_signal_nulling = false, anatomy = :heart,
    ),
    "cine_sax" => (
        contrast = :mixed, orientation = :short_axis,
        sequence = "balanced steady-state free precession",
        quantitative = false, cardiac_sync = :retrospective,
        phase_contrast = false, blood_signal_nulling = false, anatomy = :heart,
    ),
    "cine_lvot" => (
        contrast = :mixed, orientation = :lvot,
        sequence = "balanced steady-state free precession",
        quantitative = false, cardiac_sync = :retrospective,
        phase_contrast = false, blood_signal_nulling = false, anatomy = :heart,
    ),
    # T1/T2 mapping: SAX view and pulse sequences confirmed against the CMRxRecon2024
    # dataset paper (Wang et al., Radiology: AI 2025) — "the modified
    # Look-Locker inversion recovery-fast low angle shot sequence was used for T1
    # mapping" / "the T2-prepared-fast low angle shot sequence was used for T2 mapping",
    # both "with SAX view". Fixes the pre-verification guess of "T2-prepared balanced
    # SSFP" (T2-prep is FLASH/spoiled-gradient-echo based here, not bSSFP).
    "t1map" => (
        contrast = :t1, orientation = :short_axis,
        sequence = "modified Look-Locker inversion recovery (fast low angle shot readout)",
        quantitative = true, cardiac_sync = nothing,
        phase_contrast = false, blood_signal_nulling = false, anatomy = :heart,
    ),
    "t2map" => (
        contrast = :t2, orientation = :short_axis,
        sequence = "T2-prepared fast low angle shot",
        quantitative = true, cardiac_sync = nothing,
        phase_contrast = false, blood_signal_nulling = false, anatomy = :heart,
    ),
    "tagging" => (
        contrast = :tagging, orientation = :short_axis, sequence = "tagged cine (SPAMM)",
        quantitative = false, cardiac_sync = :retrospective,
        phase_contrast = false, blood_signal_nulling = false, anatomy = :heart,
    ),
    "flow2d" => (
        contrast = :flow_encoded, orientation = nothing, sequence = nothing,
        quantitative = false, cardiac_sync = nothing,
        phase_contrast = true, blood_signal_nulling = false, anatomy = :heart,
    ),
    "blackblood" => (
        # Sequence and SAX view confirmed against the dataset paper: "the turbo
        # spin-echo sequence was used for black-blood under breath hold" / "black-blood
        # with SAX view" (Wang et al. 2025). The paper does not state a T1 vs
        # T2 weighting for this sequence (no TE/TR given), so contrast genuinely stays
        # unknown — that is the source's own gap, not an unverified guess.
        contrast = nothing, orientation = :short_axis, sequence = "turbo spin echo",
        quantitative = false, cardiac_sync = nothing,
        phase_contrast = false, blood_signal_nulling = true, anatomy = :heart,
    ),
    "aorta_sag" => (
        contrast = :mixed, orientation = :sagittal, sequence = nothing,
        quantitative = false, cardiac_sync = nothing,
        phase_contrast = false, blood_signal_nulling = false, anatomy = :aorta,
    ),
    "aorta_tra" => (
        contrast = :mixed, orientation = :axial, sequence = nothing,
        quantitative = false, cardiac_sync = nothing,
        phase_contrast = false, blood_signal_nulling = false, anatomy = :aorta,
    ),
)

"""
    _cardiac_series(stem) -> NamedTuple

Decode a CMRxRecon(-300) file stem or `modality` string (e.g. `"cine_sax"`, `"Cine SAX"`,
`"T1map"`, `"aorta_tra"`) into `(contrast, orientation, sequence, quantitative,
cardiac_sync, phase_contrast, blood_signal_nulling, anatomy)`. Unrecognised stems return
`nothing` for everything but the anatomy.
"""
function _cardiac_series(stem::AbstractString)
    key = lowercase(replace(strip(String(stem)), r"[\s\-]+" => "_"))
    return get(
        _CARDIAC_SERIES, key,
        (
            contrast = nothing, orientation = nothing, sequence = nothing,
            quantitative = nothing, cardiac_sync = nothing,
            phase_contrast = nothing, blood_signal_nulling = nothing, anatomy = :heart,
        ),
    )
end

# Parse every row of an offset-map CSV with `row_to_entry(row, col)`, dropping rows it
# rejects (`nothing`). Shared by every map-backed source.
function _parse_offset_map(
        path::AbstractString, row_to_entry; key_column::AbstractString = "path",
    )::Vector{DatasetEntry}
    parsed = _read_offset_map(path; key_column = key_column)
    parsed === nothing && return DatasetEntry[]
    data, col = parsed
    entries = DatasetEntry[]
    for row in eachrow(data)
        e = row_to_entry(row, col)
        e === nothing || push!(entries, e)
    end
    return entries
end
