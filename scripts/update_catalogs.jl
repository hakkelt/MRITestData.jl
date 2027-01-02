# Regenerate the catalog tables of OCMR and mridata.org.
#
#   julia --project=. scripts/update_catalogs.jl [outdir]
#
# Writes `ocmr.tsv` and `mridata.tsv` to `outdir` (default: `data/`).
# `.github/workflows/catalog.yml` runs this on a schedule and publishes the tables on the
# `catalog` branch, where the package fetches them. Run it by hand before a release to update
# the copies in `data/`, which the package uses without a network.
#
# A failed request or an implausible result leaves the table of that provider as it was. The
# other table is still written, and the script exits with an error.

using MRITestData
using MRITestData: Downloads

include(joinpath(@__DIR__, "catalogs", "common.jl"))
include(joinpath(@__DIR__, "catalogs", "ocmr.jl"))
include(joinpath(@__DIR__, "catalogs", "mridata.jl"))

const OCMR_CSV_URL = "https://ocmr.s3.amazonaws.com/ocmr_data_attributes.csv"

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

# ── Output ────────────────────────────────────────────────────────────────────────

# The table of `entries`, which must be `n` and have a size for most files.
function checked_table(entries, n)
    length(entries) == n || error("$(length(entries)) entries instead of $(n)")
    sized = count(e -> e.size_bytes !== nothing, entries)
    sized >= 0.9n || error("only $(sized) of $(n) files have a size")
    @info "$(n) entries, $(n - sized) without a size"
    return _catalog_table(entries)
end

function make_ocmr()
    csv = ocmr_csv(http_get(OCMR_CSV_URL))
    return checked_table(ocmr_entries(csv), count('\n', csv) - 1)
end

function make_mridata()
    datasets = add_sizes!(scrape_mridata(mridata_page))
    return checked_table(mridata_entries(datasets), length(datasets))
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
    tables = ["ocmr.tsv" => make_ocmr, "mridata.tsv" => make_mridata]
    return write_tables(outdir, tables)
end

abspath(PROGRAM_FILE) == (@__FILE__) && exit(main(ARGS) ? 0 : 1)
