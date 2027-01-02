# Entries of mridata.org, from the pages of mridata.org/list.
#
# The site has no JSON API, but /list renders one fully populated card per dataset: a
# `<div class="card my-2">` block with a summary table (Project, Anatomy, Fullysampled,
# Uploader) and a detail table of `<th>Field</th><td>value</td>` pairs.

const MRIDATA_LIST_URL = "http://mridata.org/list"

# Address of the file for users. It redirects to the storage server, and mridata.org counts every
# request to it as a download, a HEAD request too.
mridata_url(id) = "http://mridata.org/download/$(id)"

# Address that `mridata_url` redirects to.
mridata_file_url(id) = "https://mridata-org-assets.s3.amazonaws.com/media/$(id).h5"

const _UUID_RE = r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"

# Split the page into per-dataset card blocks. Each dataset is wrapped in
# `<div class="card my-2">`; splitting on that marker gives one block per card
# (the first chunk is page chrome and is dropped by the no-UUID guard downstream).
_split_mridata_cards(html::AbstractString) = split(html, "<div class=\"card my-2\">")

# Pull a single field out of a card block. mridata renders two shapes:
#   detail table:  <th ...>Label</th> <td>value</td>
#   summary table: >Label:</td> <td ...>value</td>
# We try the detail form first, then the summary form, and collapse whitespace.
function _card_field(card::AbstractString, label::AbstractString)
    th = Regex("<th[^>]*>\\s*" * _re_escape(label) * "\\s*</th>\\s*<td>\\s*(.*?)\\s*</td>", "is")
    m = match(th, card)
    if m === nothing
        td = Regex(">\\s*" * _re_escape(label) * ":\\s*</td>\\s*<td[^>]*>\\s*(.*?)\\s*</td>", "is")
        m = match(td, card)
    end
    m === nothing && return nothing
    val = strip(replace(m.captures[1], r"\s+" => " "))
    return isempty(val) ? nothing : val
end

# Minimal regex-escape for field labels (they contain only word chars/spaces today,
# but escaping keeps the matcher correct if a label ever gains punctuation).
_re_escape(s::AbstractString)::String = replace(s, r"([\\^$.|?*+()\[\]{}])" => s"\\\1")

# Map mridata's free-text vendor string to our vendor Symbol vocabulary.
function _normalize_vendor(s::AbstractString)
    v = lowercase(s)
    occursin("siemens", v) && return "siemens"
    occursin("philips", v) && return "philips"
    (occursin("ge ", v) || v == "ge" || occursin("general electric", v)) && return "ge"
    return v
end

# Map mridata's anatomy label onto the allowed values. mridata.org's site lists dozens of anatomy
# labels beyond this package's curated DICOM Body Part Examined subset (hip, shoulder,
# spine, phantom, "Fruits/Vegetables" test scans, ...); anything not recognised becomes
# "other" (a real, queryable value — see taxonomy.jl) rather than failing validation.
function _normalize_anatomy(s::AbstractString)
    v = lowercase(s)
    occursin("knee", v) && return "knee"
    occursin("brain", v) && return "brain"
    (occursin("cardiac", v) || occursin("heart", v)) && return "heart"
    occursin("breast", v) && return "breast"
    occursin("prostate", v) && return "prostate"
    occursin("aorta", v) && return "aorta"
    (occursin("neck", v) || occursin("larynx", v) || occursin("pharynx", v)) && return "pharynx_larynx"
    occursin("chest", v) && return "chest"
    occursin("abdomen", v) && return "abdomen"
    return "other"
end

# "Yes"/"No" -> Bool; anything else (e.g. "Unknown") -> nothing.
function _yesno(s::AbstractString)
    v = lowercase(strip(s))
    v == "yes" && return true
    v == "no" && return false
    return nothing
end

# The numbers in a text such as "270.0 mm x 270.0 mm x 4.5 mm" or "111 &deg;", of which there must
# be `n`.
function _numbers(s::AbstractString, n::Integer)
    numbers = [parse(Float64, m.match) for m in eachmatch(r"\d+(?:\.\d+)?", s)]
    length(numbers) == n || error("expected $(n) numbers in $(repr(s))")
    return numbers
end

const _SCANNER_MODELS = Dict(
    "Skyra" => "MAGNETOM Skyra", "Espree" => "MAGNETOM Espree",
    "Prisma_fit" => "MAGNETOM Prisma", "MAGNETOM Vida fit" => "MAGNETOM Vida",
    "Orchestra SDK" => nothing,      # the software that wrote the file
)

# Sequence and echo type. GE files state only the scanning sequence ("SE", "RM" for research
# mode), which does not tell a fast spin echo from a spin echo, but their projects do.
function _mridata_sequence(type::AbstractString, project::AbstractString)
    (type == "TurboSpinEcho" || occursin("FSE", project)) && return ("turbo spin echo", :spin)
    type == "Flash" && return ("spoiled gradient echo", :gradient)
    return (nothing, type == "SE" ? :spin : nothing)
end

# The entry for a card.
function mridata_entry(card::AbstractDict)
    fields = Dict{Symbol, Any}()
    put(key, value) = value === nothing || (fields[key] = value)
    for key in (:fully_sampled, :receiver_channels, :institution, :size_bytes)
        put(key, get(card, String(key), nothing))
    end
    for key in (:anatomy, :vendor, :trajectory)
        haskey(card, String(key)) && put(key, Symbol(card[String(key)]))
    end
    put(:protocol_name, get(card, "protocol", nothing))
    model = get(card, "model", nothing)
    put(:scanner_model, get(_SCANNER_MODELS, model, model))
    sequence, echo_type = _mridata_sequence(get(card, "sequence_type", ""), get(card, "project", ""))
    put(:sequence, sequence)
    put(:echo_type, echo_type)
    for (key, label) in (
            (:repetition_time_ms, "repetition_time"), (:echo_time_ms, "echo_time"),
            (:flip_angle_deg, "flip_angle"),
        )
        haskey(card, label) || continue
        value = only(_numbers(card[label], 1))
        value > 0 && put(key, value)
    end

    # Spectroscopy data has the matrix 2 x 2 x 1.
    matrix = haskey(card, "matrix_size") ? Int.(_numbers(card["matrix_size"], 3)) : [0, 0, 0]
    if maximum(matrix) > 2
        x, y, z = _numbers(card["field_of_view"], 3)
        slices = max(matrix[3], haskey(card, "slices") ? parse(Int, card["slices"]) : 0)
        put(:matrix_size, (matrix[1], matrix[2]))
        put(:fov_mm, (x, y))
        put(:num_slices, slices)
        # The third number is the slice thickness of a 2D scan, and the thickness of the whole
        # slab of a 3D one. The matrix does not tell them apart: some 2D scans state the number of
        # slices there, and some 3D scans have it as the number of slices.
        put(:acquisition_dim, z < 50 ? 2 : 3)
        put(:slice_thickness_mm, z < 50 ? z : z / slices)
    end
    return DatasetEntry(;
        source = :mridata, id = card["id"], name = card["id"], fields...,
        _field_strengths(get(card, "field_strength", nothing))...,
        location = FileLocation(mridata_url(card["id"]); access = REDIRECTING_URL),
        extra = [
            key => key in _NUMERIC_EXTRA ? parse(Int, card[key]) : card[key] for key in ("project", "coil_name", "contrasts", "repetitions", "upload_date")
                if haskey(card, key)
        ],
    )
end

# "trajectoryType.CARTESIAN" / "cartesian" -> "cartesian"; "...RADIAL" -> "radial".
function _normalize_trajectory(s::AbstractString)
    v = lowercase(s)
    occursin("cartesian", v) && return "cartesian"
    occursin("epi", v) && return "epi"
    occursin("golden", v) && return "goldenangle"
    occursin("radial", v) && return "radial"
    occursin("spiral", v) && return "spiral"
    return "other"
end

# Parse a full card block into a dictionary. Returns
# `nothing` for blocks with no UUID (page chrome). Unknown fields are simply left
# out, so the catalog reader's defaults apply.
function scrape_mridata_card(card::AbstractString)
    um = match(_UUID_RE, card)
    um === nothing && return nothing
    d = Dict{String, Any}("id" => lowercase(um.match))

    anat = _card_field(card, "Anatomy")
    anat === nothing || (d["anatomy"] = _normalize_anatomy(anat))

    vend = _card_field(card, "System Vendor")
    vend === nothing || (d["vendor"] = _normalize_vendor(vend))

    fs = _card_field(card, "Fullysampled")
    if fs !== nothing
        b = _yesno(fs)
        b === nothing || (d["fully_sampled"] = b)
    end

    fld = _card_field(card, "System Field Strength")  # e.g. "2.89362 T"
    if fld !== nothing
        fm = match(r"[-+]?\d*\.?\d+", fld)
        fm === nothing || (d["field_strength"] = parse(Float64, fm.match))
    end

    ch = _card_field(card, "Number of Channels")
    if ch !== nothing
        cm = match(r"\d+", ch)
        cm === nothing || (d["receiver_channels"] = parse(Int, cm.match))
    end

    traj = _card_field(card, "Trajectory")
    traj === nothing || (d["trajectory"] = _normalize_trajectory(traj))

    # Text of the site, converted by `mridata_entry`.
    for (key, label) in (
            "matrix_size" => "Matrix Size",
            "project" => "Project",
            "model" => "System Model",
            "coil_name" => "Coil Name",
            "institution" => "Institution Name",
            "protocol" => "Protocol Name",
            "series_description" => "Series Description",
            "sequence_type" => "Sequence Type",
            "slices" => "Number of Slices",
            "repetitions" => "Number of Repetition",
            "contrasts" => "Number of Contrasts",
            "field_of_view" => "Field Of View",
            "echo_time" => "Echo Time",
            "repetition_time" => "Repetition Time",
            "flip_angle" => "Flip Angle",
            "upload_date" => "Upload Date",
        )
        v = _card_field(card, label)
        v === nothing || (d[key] = v)
    end

    return d
end

# All datasets of the site by id. `get_page(n)` returns the HTML of page `n`. The number of
# cards must match the total that the page states.
function scrape_mridata(get_page)
    datasets = Dict{String, Dict{String, Any}}()
    total = nothing
    for page in Iterators.countfrom(1)
        html = get_page(page)
        m = match(r"Total\s+(\d+)\s+datasets"i, html)
        m === nothing && error("page $(page) of mridata.org/list does not state the number of datasets")
        total = parse(Int, m.captures[1])
        known = length(datasets)
        for card in _split_mridata_cards(html)
            d = scrape_mridata_card(card)
            d === nothing || (datasets[d["id"]] = d)
        end
        (length(datasets) == known || length(datasets) >= total) && break
    end
    length(datasets) == total ||
        error("found $(length(datasets)) datasets on mridata.org, but the site states $(total)")
    return datasets
end

mridata_page(n) = http_get(n == 1 ? MRIDATA_LIST_URL : string(MRIDATA_LIST_URL, "?page=", n))

add_sizes!(datasets) = add_sizes!(remote_sizes, datasets)
function add_sizes!(sizes_of, datasets)
    ids = sort!(collect(keys(datasets)))
    for (id, size) in zip(ids, sizes_of(mridata_file_url.(ids)))
        size === nothing || (datasets[id]["size_bytes"] = size)
    end
    return datasets
end

# Entries sorted by id, so that two runs differ only where the data do.
mridata_entries(datasets) = [mridata_entry(datasets[id]) for id in sort!(collect(keys(datasets)))]
