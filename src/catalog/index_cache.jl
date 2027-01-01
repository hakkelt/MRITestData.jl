# Dataset index: the file that a source's catalog is read from.
#
# The package ships a table for every source in `data/`. For a source with `updated = true`, newer
# versions are published on the `catalog` branch of the repository, by
# `.github/workflows/catalog.yml`. The package fetches them on first use, after `INDEX_TTL_DAYS`, and
# on `refresh_index`. Without a network the shipped tables are used.
#
# Layout under the package Scratch space (independent of the configured download path):
#   <scratch>/index/v1/<source>.tsv              the fetched index
#   <scratch>/index/v1/<source>.index_meta.toml  sidecar: fetched_at, url

# Directory of the published tables. The last part is the version of the table format: a
# package version keeps reading the format that it knows.
const _INDEX_FORMAT = "v1"
const INDEX_URL = Ref("https://raw.githubusercontent.com/hakkelt/MRITestData.jl/catalog/$(_INDEX_FORMAT)")

_bundled_index_path(source::Symbol) = joinpath(_DATA_DIR, "$(source).tsv")

function _index_dir()
    # The index does not follow the configured download path: it lives under the Scratch space.
    # A non-empty `CACHE_DIR` still wins so tests can redirect it to a temp dir.
    root = !isempty(CACHE_DIR[]) ? CACHE_DIR[] : _SCRATCH_DIR[]
    isempty(root) && error("cache directory not initialised; is MRITestData loaded?")
    return mkpath(joinpath(root, "index", _INDEX_FORMAT))
end

"""
    index_path(source) -> String

Path to the cached index file for `source` (may not exist yet).
"""
index_path(source::Symbol) = joinpath(_index_dir(), "$(source).tsv")

_index_meta_path(source::Symbol) = joinpath(_index_dir(), "$(source).index_meta.toml")

function _read_index_meta(source::Symbol)
    mp = _index_meta_path(source)
    isfile(mp) || return Dict{String, Any}()
    return TOML.parsefile(mp)
end

function _write_index_meta(source::Symbol, url::AbstractString)
    meta = Dict{String, Any}("fetched_at" => round(Int, time()), "url" => url)
    open(_index_meta_path(source), "w") do io
        TOML.print(io, meta)
    end
    return meta
end

"""
    index_age_days(source) -> Union{Float64,Nothing}

Days since the index of `source` was fetched, or `nothing` if it never was and the index
shipped with the package is in use.
"""
function index_age_days(source::Symbol)
    meta = _read_index_meta(source)
    haskey(meta, "fetched_at") || return nothing
    return (time() - Float64(meta["fetched_at"])) / 86400
end

_index_source_url(source::Symbol) = string(INDEX_URL[], "/", source, ".tsv")

# Replace `dest` by the published index, once the download is known to hold entries.
function _fetch_index(source::Symbol, url::AbstractString, dest::AbstractString)
    tmp = dest * ".part"
    try
        Downloads.download(url, tmp; timeout = 30.0)
        isempty(_read_catalog(tmp, source)) && error("$(url) holds no dataset")
        mv(tmp, dest; force = true)
    finally
        rm(tmp; force = true)
    end
    _write_index_meta(source, url)
    return dest
end

"""
    ensure_index(source; force=false, ttl_days=INDEX_TTL_DAYS[], offline=false) -> String

Return the path to a usable index file for `source`:

- the file shipped with the package if no others are published (`updated = false`);
- the cached index if it is younger than `ttl_days`;
- otherwise the published index, which is fetched into the cache.

If the fetch fails, or if `offline=true`, the result is the cached index if there is one and
the shipped index if not. A failed fetch warns and does not throw.
"""
function ensure_index(source::Symbol; force::Bool = false, ttl_days::Real = INDEX_TTL_DAYS[], offline::Bool = false)
    _source(source).updated || return _bundled_index_path(source)

    cached = index_path(source)
    fallback = isfile(cached) ? cached : _bundled_index_path(source)
    offline && return fallback

    age = index_age_days(source)
    !force && isfile(cached) && age !== nothing && age < ttl_days && return cached

    url = _index_source_url(source)
    try
        return _fetch_index(source, url, cached)
    catch err
        which = fallback == cached ? "the copy fetched earlier" : "the copy shipped with the package"
        @warn "Failed to fetch the $(source) index; using $(which)" exception = err age_days = age
        return fallback
    end
end

"""
    refresh_index(source) -> String
    refresh_index() -> Vector{String}

Fetch the published index of `source`, or of every source, without waiting for the refresh
period, and return the index path(s). The published tables of OCMR and mridata.org are updated
between package releases. Every other source has only the index shipped with the package, whose
path is returned.
"""
refresh_index(source::Symbol) = ensure_index(source; force = true)
refresh_index() = asyncmap(s -> refresh_index(s.name), _SOURCES)
