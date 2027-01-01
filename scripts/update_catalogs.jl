# Regenerate the catalog tables of OCMR and mridata.org.
#
#   julia --project=. scripts/update_catalogs.jl [outdir]
#
# Writes `ocmr_attributes.csv` and `mridata_index.toml` to `outdir` (default: `data/`).
# `.github/workflows/catalog.yml` runs this on a schedule and publishes the tables on the
# `catalog` branch, where the package fetches them. Run it by hand before a release to update
# the copies in `data/`, which the package uses without a network.
#
# A failed request or an implausible result leaves the table of that provider as it was. The
# other table is still written, and the script exits with an error.

using MRITestData
using MRITestData: Downloads, TOML

const OCMR_CSV_URL = "https://ocmr.s3.amazonaws.com/ocmr_data_attributes.csv"
const MRIDATA_LIST_URL = "http://mridata.org/list"

# The file that `MRITestData.mridata_url` redirects to. mridata.org counts every request to the
# redirecting address as a download, a HEAD request too, so sizes are read from here.
mridata_file_url(id) = "https://mridata-org-assets.s3.amazonaws.com/media/$(id).h5"

# ── Requests ──────────────────────────────────────────────────────────────────────

_with_retries(f) = retry(f; delays = ExponentialBackOff(; n = 4, first_delay = 2, factor = 3))()

http_get(url) = _with_retries() do
    String(take!(Downloads.download(url, IOBuffer(); timeout = 60)))
end

# Size of the file behind `url`, or `nothing` if the server has no such file.
function remote_size(url)::Union{Int, Nothing}
    return _with_retries() do
        resp = Downloads.request(url; method = "HEAD", output = devnull, timeout = 60)
        resp.status in (403, 404) && return nothing
        resp.status == 200 || error("HEAD $(url) returned status $(resp.status)")
        i = findlast(h -> lowercase(first(h)) == "content-length", resp.headers)
        i === nothing && error("HEAD $(url) returned no Content-Length")
        return parse(Int, last(resp.headers[i]))
    end
end

remote_sizes(urls) = asyncmap(remote_size, urls; ntasks = 8)

# ── OCMR ──────────────────────────────────────────────────────────────────────────

# The provider's table with a `size_bytes` column appended; rows without a file name are dropped.
function ocmr_table(csv::AbstractString, sizes_of = remote_sizes)
    header, rows... = filter(!isempty, strip.(split(csv, '\n')))
    startswith(header, "file name,") || error("unexpected OCMR header: $(header)")
    filter!(row -> !startswith(row, ','), rows)
    sizes = sizes_of([MRITestData.ocmr_url(first(split(row, ','))) for row in rows])
    lines = [string(row, ',', something(size, "")) for (row, size) in zip(rows, sizes)]
    return join([string(header, ",size_bytes"); lines], '\n') * '\n'
end

# ── mridata.org ───────────────────────────────────────────────────────────────────
#
# The site has no JSON API, but /list renders one fully populated card per dataset: a
# `<div class="card my-2">` block with a summary table (Project, Anatomy, Fullysampled,
# Uploader) and a detail table of `<th>Field</th><td>value</td>` pairs.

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

# Map mridata's anatomy label onto ANATOMIES. mridata.org's site lists dozens of anatomy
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

# Parse "512 x 512 x 240" -> (512, 512, 240). Returns an empty vector if unparseable.
function _parse_matrix_size(s::AbstractString)
    dims = Int[]
    for m in eachmatch(r"\d+", s)
        push!(dims, parse(Int, m.match))
    end
    return dims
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

# Parse a full card block into a metadata dict in the bundled-TOML shape. Returns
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

    # Matrix size drives acquisition_dim and provides a useful size hint. Some cards carry
    # a placeholder "2 x 2 x 1" (metadata not populated upstream) — treat a degenerate
    # matrix as "unknown" rather than asserting 2D.
    msz = _card_field(card, "Matrix Size")
    if msz !== nothing
        dims = _parse_matrix_size(msz)
        if length(dims) >= 3 && maximum(dims) > 2
            d["matrix_size"] = join(dims, "x")
            d["acquisition_dim"] = dims[3] > 1 ? 3 : 2
        end
    end

    # Everything else is preserved verbatim under `extra` for downstream filtering
    # and display. These are optional and skipped when absent.
    for (key, label) in (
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
        size === nothing || (datasets[id]["approx_size_bytes"] = size)
    end
    return datasets
end

# Entries sorted by id and keys by name, so that two runs differ only where the data do.
function mridata_table(datasets)
    table = Dict("dataset" => [datasets[id] for id in sort!(collect(keys(datasets)))])
    return sprint(io -> TOML.print(io, table; sorted = true))
end

# ── Output ────────────────────────────────────────────────────────────────────────

# Entries of `parse_entries` for `table`, checked to be `n` and to have a size for most files.
function check_table(parse_entries, table, n)
    entries = mktemp() do path, io
        write(io, table)
        close(io)
        parse_entries(path)
    end
    length(entries) == n || error("the package reads $(length(entries)) of $(n) entries")
    sized = count(e -> e.approx_size_bytes !== nothing, entries)
    sized >= 0.9n || error("only $(sized) of $(n) files have a size")
    @info "$(n) entries, $(n - sized) without a size"
    return entries
end

function make_ocmr()
    table = ocmr_table(http_get(OCMR_CSV_URL))
    check_table(MRITestData._ocmr_entries, table, count('\n', table) - 1)
    return table
end

function make_mridata()
    datasets = scrape_mridata(mridata_page)
    table = mridata_table(add_sizes!(datasets))
    check_table(MRITestData._mridata_entries, table, length(datasets))
    return table
end

# Write the result of each function in `tables` (file name => function). Returns whether all
# succeeded.
function write_tables(outdir, tables)
    ok = true
    for (name, make) in tables
        try
            write(joinpath(outdir, name), make())
        catch err
            @error "$(name) is not updated" exception = (err, catch_backtrace())
            ok = false
        end
    end
    return ok
end

function main(args)
    outdir = isempty(args) ? joinpath(@__DIR__, "..", "data") : only(args)
    isdir(outdir) || error("no such directory: $(outdir)")
    tables = ["ocmr_attributes.csv" => make_ocmr, "mridata_index.toml" => make_mridata]
    return write_tables(outdir, tables)
end

abspath(PROGRAM_FILE) == (@__FILE__) && exit(main(ARGS) ? 0 : 1)
