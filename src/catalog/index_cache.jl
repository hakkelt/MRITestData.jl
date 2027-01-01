# Dataset index: the file that a source's catalog is read from.
#
# Most sources read a map that ships with the package in `data/`. The tables of OCMR and
# mridata.org ship too, but newer versions are published on the `catalog` branch of the
# repository, by `.github/workflows/catalog.yml`. The package fetches them on first use, after
# `INDEX_TTL_DAYS`, and on `refresh_index`. Without a network the shipped tables are used.
#
# Layout under the package Scratch space (independent of the configured download path):
#   <scratch>/index/v1/<source>.<ext>            the fetched index
#   <scratch>/index/v1/<source>.index_meta.toml  sidecar: fetched_at, url

# Directory of the published tables. The last part is the version of the table format: a
# package version keeps reading the format that it knows.
const _INDEX_FORMAT = "v1"
const INDEX_URL = Ref("https://raw.githubusercontent.com/hakkelt/MRITestData.jl/catalog/$(_INDEX_FORMAT)")

"""
    _is_static_index(source) -> Bool

Whether the index of `source` only ships with the package. For such a source
[`ensure_index`](@ref) returns `_bundled_index_path`, and `refresh_index` has nothing to fetch.
False for OCMR and mridata.org, whose tables are also published between releases.
"""
_is_static_index(::AbstractSource) = false

# Index shipped with the package. Defined per source in the catalog reader files.
function _bundled_index_path end

# Catalog entries read from an index file. Defined for the sources that are not static.
function _parse_index end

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
index_path(s::AbstractSource) =
    joinpath(_index_dir(), string(source_name(s), last(splitext(_bundled_index_path(s)))))

_index_meta_path(s::AbstractSource) = joinpath(_index_dir(), string(source_name(s), ".index_meta.toml"))

function _read_index_meta(s::AbstractSource)
    mp = _index_meta_path(s)
    isfile(mp) || return Dict{String, Any}()
    return TOML.parsefile(mp)
end

function _write_index_meta(s::AbstractSource, url::AbstractString)
    meta = Dict{String, Any}("fetched_at" => round(Int, time()), "url" => url)
    open(_index_meta_path(s), "w") do io
        TOML.print(io, meta)
    end
    return meta
end

"""
    index_age_days(source) -> Union{Float64,Nothing}

Days since the index of `source` was fetched, or `nothing` if it never was and the index
shipped with the package is in use.
"""
function index_age_days(s::AbstractSource)
    meta = _read_index_meta(s)
    haskey(meta, "fetched_at") || return nothing
    return (time() - Float64(meta["fetched_at"])) / 86400
end

_index_source_url(s::AbstractSource) = string(INDEX_URL[], "/", basename(_bundled_index_path(s)))

# Replace `dest` by the published index, once the download is known to hold entries.
function _fetch_index(s::AbstractSource, url::AbstractString, dest::AbstractString)
    tmp = dest * ".part"
    try
        Downloads.download(url, tmp; timeout = 30.0)
        isempty(_parse_index(s, tmp)) && error("$(url) holds no dataset")
        mv(tmp, dest; force = true)
    finally
        rm(tmp; force = true)
    end
    _write_index_meta(s, url)
    return dest
end

"""
    ensure_index(source; force=false, ttl_days=INDEX_TTL_DAYS[], offline=false) -> String

Return the path to a usable index file for `source`:

- the file shipped with the package if the index is static (`_is_static_index`);
- the cached index if it is younger than `ttl_days`;
- otherwise the published index, which is fetched into the cache.

If the fetch fails, or if `offline=true`, the result is the cached index if there is one and
the shipped index if not. A failed fetch warns and does not throw.
"""
function ensure_index(s::AbstractSource; force::Bool = false, ttl_days::Real = INDEX_TTL_DAYS[], offline::Bool = false)
    _is_static_index(s) && return _bundled_index_path(s)

    cached = index_path(s)
    fallback = isfile(cached) ? cached : _bundled_index_path(s)
    offline && return fallback

    age = index_age_days(s)
    !force && isfile(cached) && age !== nothing && age < ttl_days && return cached

    url = _index_source_url(s)
    try
        return _fetch_index(s, url, cached)
    catch err
        which = fallback == cached ? "the copy fetched earlier" : "the copy shipped with the package"
        @warn "Failed to fetch the $(source_name(s)) index; using $(which)" exception = err age_days = age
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
refresh_index(s::AbstractSource) = ensure_index(s; force = true)
refresh_index() = asyncmap(refresh_index, list_sources())
