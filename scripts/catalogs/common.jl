# What the rules of the sources share: reading the maps, fixed vocabularies, and writing the tables
# that the package reads (src/catalog/table.jl).

using MRITestData
using MRITestData: Access, DatasetEntry, FileLocation, PUBLIC_URL, REDIRECTING_URL, SIGNED_URL,
    SYNAPSE_PARTS, TARGZ_MEMBER, TARXZ_MEMBER, WHOLE_FILE, ZIP_MEMBER, _NUMERIC_EXTRA,
    _archive_parts

# ── Maps ───────────────────────────────────────────────────────────────
# Text of a cell, "" when there is no such column.
function _csv_cell_str(row, col, key)
    i = get(col, key, 0)
    return i == 0 ? "" : strip(row[i])
end

_csv_cell_int(row, col, key) = _csv_number(Int, _csv_cell_str(row, col, key))
_csv_cell_float(row, col, key) = _csv_number(Float64, _csv_cell_str(row, col, key))
_csv_number(::Type{T}, s) where {T} = isempty(s) ? nothing : parse(T, s)

# Rows of a CSV file without quoted cells, and the position of every column.
function _read_offset_map(path::AbstractString; key_column::AbstractString = "path")
    lines = filter(!isempty, readlines(path))
    any(contains('"'), lines) && error("$(path) has quoted cells")
    header = strip.(split(first(lines), ','))
    col = Dict(h => i for (i, h) in enumerate(header))
    haskey(col, key_column) || error("$(path) has no column $(key_column)")
    return [split(line, ',') for line in lines[2:end]], col
end

# The entries that `row_to_entry(row, col)` makes of the rows. It returns `nothing` for an empty row.
function _parse_offset_map(path::AbstractString, row_to_entry; key_column::AbstractString = "path")
    rows, col = _read_offset_map(path; key_column)
    return DatasetEntry[e for e in (row_to_entry(row, col) for row in rows) if e !== nothing]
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
    _normalize_split(s) -> Union{Symbol,Nothing}

Map a source's own split/set vocabulary (`"train"`, `"multicoil_train"`, `"TrainingSet"`,
`"validation"`, `"DemoData"`, `"gre"`, ...) onto `allowed_values(:split)`. `nothing` when `s` is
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


# ── Tables ─────────────────────────────────────────────────────────────

_cell_text(::Nothing) = ""
_cell_text(v::Tuple) = join(v, 'x')
_cell_text(v) = string(v)

function _location_cells(prefix, l::FileLocation)
    cells = Pair{String, Any}["address" => l.address, "access" => l.access, "packing" => l.packing]
    l.packing === WHOLE_FILE ||
        append!(cells, Pair{String, Any}["offset" => l.offset, "stored_bytes" => l.stored_bytes, "deflated" => l.deflated])
    return [prefix * name => _cell_text(v) for (name, v) in cells]
end

function _entry_cells(e::DatasetEntry)
    cells = Pair{String, String}[]
    for field in fieldnames(DatasetEntry)
        field in (:source, :location, :calibration, :extra) && continue
        value = getfield(e, field)
        field === :name && value == e.id && continue
        push!(cells, String(field) => _cell_text(value))
    end
    append!(cells, _location_cells("location.", e.location))
    if e.calibration !== nothing
        append!(cells, _location_cells("calibration.", e.calibration))
        push!(cells, "calibration.size" => _cell_text(e.calibration.size))
    end
    return append!(cells, sort!(["extra." * k => _cell_text(v) for (k, v) in e.extra]))
end

"""
    catalog_table(entries) -> String

The table with `entries`, in the format that the package reads.
"""
function catalog_table(entries::AbstractVector{DatasetEntry})
    isempty(entries) && error("no entries")
    allunique(e.id for e in entries) || error("an id occurs more than once")
    rows = [Dict(_entry_cells(e)) for e in entries]
    names = unique(first(cell) for e in entries for cell in _entry_cells(e))
    constants, columns = String[], String[]
    for name in names
        values = unique(get(row, name, "") for row in rows)
        any(v -> contains(v, r"[\t\r\n]"), values) && error("a value of $(name) has a tab or a line break")
        if name == "id" || length(values) > 1
            push!(columns, name)
        elseif values != [""]
            push!(constants, string('#', name, '\t', only(values)))
        end
    end
    lines = [join((get(row, name, "") for name in columns), '\t') for row in rows]
    return join([constants; join(columns, '\t'); lines], '\n') * '\n'
end
