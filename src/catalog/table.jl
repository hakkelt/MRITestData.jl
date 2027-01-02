# Catalog tables: one file `data/<source>.tsv` per source, all in the same format, written by
# `scripts/build_catalogs.jl` and `scripts/update_catalogs.jl`.
#
# Cells are separated by tabs and never quoted. An empty cell is an unknown value. Lines that start
# with `#` come first and hold a column name and the value that the column has in every row. Then
# follow the names of the other columns, and one row per dataset. Columns are named after the
# fields of `DatasetEntry`, with `location.` or `calibration.` before the fields of a
# `FileLocation`, and `extra.` before the keys of `extra`. Unknown columns are ignored, and a value
# that is not in the vocabulary of its field is read as unknown: both can be in a catalog that was
# published after this version of the package.

struct CatalogTable
    constants::Dict{String, String}
    columns::Dict{String, Int}
    rows::Vector{Vector{SubString{String}}}
end

function _read_table(path::AbstractString)
    constants, columns = Dict{String, String}(), Dict{String, Int}()
    rows = Vector{SubString{String}}[]
    for line in eachline(path)
        cells = split(line, '\t')
        if isempty(columns) && startswith(line, '#')
            length(cells) == 2 || error("$(path): cannot read the line $(repr(line))")
            constants[chop(cells[1]; head = 1, tail = 0)] = cells[2]
        elseif isempty(columns)
            foreach(((i, name),) -> columns[name] = i, enumerate(cells))
        else
            length(cells) == length(columns) ||
                error("$(path): a row has $(length(cells)) cells instead of $(length(columns)): $(first(cells))")
            push!(rows, cells)
        end
    end
    return CatalogTable(constants, columns, rows)
end

# Text of a cell, "" when the table has no such column.
function _cell(table::CatalogTable, row, name::String)::SubString{String}
    i = get(table.columns, name, 0)
    return i == 0 ? SubString(get(table.constants, name, "")) : row[i]
end

_parse_cell(::Type{String}, text) = String(text)
_parse_cell(::Type{Symbol}, text) = Symbol(text)
_parse_cell(::Type{T}, text) where {T <: Union{Bool, Int, Float64}} = parse(T, text)
function _parse_cell(::Type{NTuple{2, T}}, text) where {T}
    first_number, second_number = split(text, 'x')
    return (parse(T, first_number), parse(T, second_number))
end

function _table_location(table::CatalogTable, row, prefix::String, size::Union{Int, Nothing})
    cell(name) = _cell(table, row, prefix * name)
    address = cell("address")
    isempty(address) && return nothing
    int(name) = (text = cell(name); isempty(text) ? 0 : parse(Int, text))
    packing = _parse_enum(Packing, cell("packing"))
    return FileLocation(
        address; access = _parse_enum(Access, cell("access")), packing, offset = int("offset"),
        stored_bytes = int("stored_bytes"), deflated = !isempty(cell("deflated")) && parse(Bool, cell("deflated")), size,
    )
end

function _parse_enum(::Type{T}, text) where {T}
    for value in instances(T)
        string(value) == text && return value
    end
    return error("unknown $(nameof(T)) $(repr(text))")
end

function _table_entry(table::CatalogTable, row, source::Symbol)
    function cell(name, ::Type{T}) where {T}
        text = _cell(table, row, name)
        isempty(text) && return nothing
        value = _parse_cell(T, text)
        # A file format that this version does not know must not pass for another one.
        name == "file_format" && return value
        vocabulary = get(_VOCABULARIES, Symbol(name), nothing)
        return vocabulary === nothing || any(known -> known === value, vocabulary)::Bool ? value : nothing
    end
    id = String(_cell(table, row, "id"))
    size_bytes = cell("size_bytes", Int)
    # The size of a file on its own is what the provider stated when the table was made. That of an
    # archive member is part of its coordinates.
    whole_file = _cell(table, row, "location.packing") == string(WHOLE_FILE)
    location = _table_location(table, row, "location.", whole_file ? nothing : size_bytes)
    location === nothing && error("$(source): no address for the dataset $(id)")
    return DatasetEntry(;
        source, id, location,
        calibration = _table_location(table, row, "calibration.", cell("calibration.size", Int)),
        name = something(cell("name", String), id),
        subject_id = cell("subject_id", String),
        cohort = cell("cohort", Symbol),
        split = cell("split", Symbol),
        repetition = cell("repetition", Int),
        vendor = cell("vendor", Symbol),
        scanner_model = cell("scanner_model", String),
        institution = cell("institution", String),
        field_strength = cell("field_strength", Float64),
        measured_field_strength = cell("measured_field_strength", Float64),
        receiver_channels = cell("receiver_channels", Int),
        coil_data = cell("coil_data", Symbol),
        anatomy = cell("anatomy", Symbol),
        contrast = cell("contrast", Symbol),
        orientation = cell("orientation", Symbol),
        protocol_name = cell("protocol_name", String),
        sequence = cell("sequence", String),
        echo_type = cell("echo_type", Symbol),
        quantitative = cell("quantitative", Bool),
        repetition_time_ms = cell("repetition_time_ms", Float64),
        echo_time_ms = cell("echo_time_ms", Float64),
        flip_angle_deg = cell("flip_angle_deg", Float64),
        acquisition_dim = cell("acquisition_dim", Int),
        num_slices = cell("num_slices", Int),
        num_frames = cell("num_frames", Int),
        matrix_size = cell("matrix_size", NTuple{2, Int}),
        fov_mm = cell("fov_mm", NTuple{2, Float64}),
        slice_thickness_mm = cell("slice_thickness_mm", Float64),
        trajectory = cell("trajectory", Symbol),
        fully_sampled = cell("fully_sampled", Bool),
        acceleration = cell("acceleration", Float64),
        undersampling_pattern = cell("undersampling_pattern", Symbol),
        partial_fourier = cell("partial_fourier", Bool),
        has_acs = cell("has_acs", Bool),
        cardiac_sync = cell("cardiac_sync", Symbol),
        phase_contrast = cell("phase_contrast", Bool),
        blood_signal_nulling = cell("blood_signal_nulling", Bool),
        contrast_agent = cell("contrast_agent", Bool),
        file_format = something(cell("file_format", Symbol), :ismrmrd),
        size_bytes,
        extra = _table_extra(table, row),
    )
end

function _table_extra(table::CatalogTable, row)
    extra = Pair{String, Union{String, Int}}[]
    for name in Iterators.flatten((keys(table.constants), keys(table.columns)))
        startswith(name, "extra.") || continue
        text = _cell(table, row, name)
        key = chopprefix(name, "extra.")
        isempty(text) || push!(extra, key => key in _NUMERIC_EXTRA ? parse(Int, text) : String(text))
    end
    return extra
end

function _read_catalog(path::AbstractString, source::Symbol)
    table = _read_table(path)
    return DatasetEntry[_table_entry(table, row, source) for row in table.rows]
end

# Entries of the tables that were read before. The key has the time and the size of the file, so
# that a new version is read again.
# `_SESSION_LOCK` protects this and the other tables that are filled in the course of a session.
const _CATALOG_CACHE = Dict{Tuple{String, Float64, Int}, Vector{DatasetEntry}}()

function _catalog_entries(s::Source; offline::Bool = _offline_mode())
    return lock(_SESSION_LOCK) do
        path = ensure_catalog(s.name; offline)
        get!(() -> _read_catalog(path, s.name), _CATALOG_CACHE, (path, mtime(path), filesize(path)))
    end
end

# ── Writing ──────────────────────────────────────────────────────────────────────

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

# The text of a table with `entries`. The column `source` is for entries of several sources.
function _catalog_table(entries::AbstractVector{DatasetEntry}; source::Bool = false)
    isempty(entries) && error("no entries")
    allunique((e.source, e.id) for e in entries) || error("an id occurs more than once")
    cells = [_entry_cells(e) for e in entries]
    source && foreach((c, e) -> pushfirst!(c, "source" => String(e.source)), cells, entries)
    rows = Dict.(cells)
    names = unique(first(cell) for c in cells for cell in c)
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
    return sprint(io -> foreach(line -> println(io, line), [constants; join(columns, '\t'); lines]))
end
