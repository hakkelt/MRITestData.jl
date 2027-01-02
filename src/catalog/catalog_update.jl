# The file that the catalog of a source is read from.
#
# The package ships a table for every source in `data/`. For a source with `updated = true`, newer
# versions are published on the `catalog` branch of the repository, by
# `.github/workflows/catalog.yml`. The package fetches them on first use, after `CATALOG_TTL_DAYS`, and
# on `refresh_catalog`. Without a network the shipped tables are used.
#
# Layout of the folder `catalog/v1/` in the download directory (see cache.jl):
#   <source>.tsv         the fetched catalog
#   <source>.meta.toml   when and from where it was fetched

# Directory of the published tables. The last part is the version of the table format: a
# package version keeps reading the format that it knows.
const _CATALOG_FORMAT = "v1"
const CATALOG_URL = Ref("https://raw.githubusercontent.com/hakkelt/MRITestData.jl/catalog/$(_CATALOG_FORMAT)")

_bundled_catalog_path(source::Symbol) = joinpath(_DATA_DIR, "$(source).tsv")

_catalog_dir() = joinpath(_download_root(), "catalog", _CATALOG_FORMAT)

# Where the fetched catalog of a source is stored. The file may not exist.
_fetched_catalog_path(source::Symbol) = joinpath(_catalog_dir(), "$(source).tsv")

_catalog_meta_path(source::Symbol) = joinpath(_catalog_dir(), "$(source).meta.toml")

function _read_catalog_meta(source::Symbol)
    mp = _catalog_meta_path(source)
    isfile(mp) || return Dict{String, Any}()
    return TOML.parsefile(mp)
end

function _write_catalog_meta(source::Symbol, url::AbstractString)
    meta = Dict{String, Any}("fetched_at" => round(Int, time()), "url" => url)
    open(_catalog_meta_path(source), "w") do io
        TOML.print(io, meta)
    end
    return meta
end

"""
    catalog_age_days(source) -> Union{Float64,Nothing}

Days since the catalog of `source` was fetched, or `nothing` if it never was and the one shipped
with the package is in use.
"""
function catalog_age_days(source::Symbol)
    meta = _read_catalog_meta(_source(source).name)
    haskey(meta, "fetched_at") || return nothing
    return (time() - Float64(meta["fetched_at"])) / 86400
end

_catalog_url(source::Symbol) = string(CATALOG_URL[], "/", source, ".tsv")

# Replace `dest` by the published catalog, once the download is known to hold entries.
function _fetch_catalog(source::Symbol, url::AbstractString, dest::AbstractString)
    _write_file(dest) do tmp
        Downloads.download(url, tmp; timeout = 15.0)
        isempty(_read_catalog(tmp, source)) && error("$(url) holds no dataset")
    end
    # Two versions can have the same size and, on a file system with coarse times, the same time.
    lock(() -> filter!(((key, _),) -> first(key) != dest, _CATALOG_CACHE), _SESSION_LOCK)
    _write_catalog_meta(source, url)
    return dest
end

# When fetching from a URL last failed in this session. Computers without a network would
# otherwise wait for every search.
const _FAILED_FETCHES = Dict{String, Float64}()
const _RETRY_SECONDS = 3600

"""
    ensure_catalog(source; force=false, ttl_days=CATALOG_TTL_DAYS, offline) -> String

Path of the catalog file to use for `source`:

- the file shipped with the package if no others are published (`updated = false`);
- the fetched catalog if it is younger than `ttl_days`;
- otherwise the published catalog, which is fetched.

If the fetch fails, or if `offline=true`, the result is the catalog fetched before if there is one
and the shipped one if not. A failed fetch warns and does not throw, and is not repeated for an
hour unless `force=true`.
"""
function ensure_catalog(source::Symbol; force::Bool = false, ttl_days::Real = CATALOG_TTL_DAYS, offline::Bool = _offline_mode())
    _source(source).updated || return _bundled_catalog_path(source)

    cached = _fetched_catalog_path(source)
    fallback = isfile(cached) ? cached : _bundled_catalog_path(source)
    offline && return fallback

    age = catalog_age_days(source)
    !force && isfile(cached) && age !== nothing && age < ttl_days && return cached

    url = _catalog_url(source)
    !force && time() - get(_FAILED_FETCHES, url, -Inf) < _RETRY_SECONDS && return fallback
    try
        _fetch_catalog(source, url, cached)
        delete!(_FAILED_FETCHES, url)
        return cached
    catch err
        _FAILED_FETCHES[url] = time()
        which = fallback == cached ? "the copy fetched earlier" : "the copy shipped with the package"
        @warn "Failed to fetch the catalog of $(source); using $(which)" exception = err age_days = age
        return fallback
    end
end

"""
    refresh_catalog(source::Symbol)
    refresh_catalog()

Fetch the latest catalog of `source`, or of every source, without waiting until the one in use is
$(CATALOG_TTL_DAYS) days old. Only the catalogs of OCMR and mridata.org are updated between package
releases; for the other sources this does nothing. If the fetch fails, a warning is shown and the
catalog in use stays.
"""
function refresh_catalog(source::Symbol)
    ensure_catalog(source; force = true)
    return nothing
end

function refresh_catalog()
    asyncmap(s -> refresh_catalog(s.name), _SOURCES)
    return nothing
end
