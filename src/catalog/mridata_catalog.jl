# mridata.org catalog. Entries come from the table that `scripts/update_catalogs.jl` writes
# from mridata.org/list. See index_cache.jl for where the file comes from.

"""Base URL pattern for mridata.org downloads (ISMRMRD `.h5` by UUID)."""
mridata_url(uuid::AbstractString) = "http://mridata.org/download/$(uuid)"

_mridata_location(uuid) = FileLocation(mridata_url(uuid); access = REDIRECTING_URL)

const _BUNDLED_MRIDATA_INDEX = normpath(joinpath(@__DIR__, "..", "..", "data", "mridata_index.toml"))
_bundled_index_path(::MridataOrg) = _BUNDLED_MRIDATA_INDEX

# Parse the symbol-valued fields defensively (TOML stores them as strings).
_sym_or_nothing(d, k) = haskey(d, k) ? Symbol(d[k]) : nothing
_sym(d, k, default) = haskey(d, k) ? Symbol(d[k]) : default

# Fields that map onto named `DatasetEntry` columns; everything else from the
# table is preserved under `extra` (matrix_size, model, protocol,
# TE/TR, institution, …) so callers can filter/inspect on it.
const _MRIDATA_NAMED_FIELDS = Set(
    [
        "id", "name", "anatomy", "vendor", "field_strength",
        "trajectory", "receiver_channels", "fully_sampled", "acquisition_dim",
        "approx_size_bytes", "sha256",
    ]
)

function _mridata_entry(d::AbstractDict)
    uuid = String(d["id"])
    extra = Dict{String, Any}()
    for (k, v) in d
        k in _MRIDATA_NAMED_FIELDS || (extra[String(k)] = v)
    end
    return DatasetEntry(;
        source = MRIDATA,
        id = uuid,
        name = get(d, "name", uuid),
        anatomy = _sym(d, "anatomy", :unknown),
        vendor = _sym_or_nothing(d, "vendor"),
        field_strength = _put_measured_field!(extra, get(d, "field_strength", nothing)),
        trajectory = _sym(d, "trajectory", :unknown),
        receiver_channels = haskey(d, "receiver_channels") ? Int(d["receiver_channels"]) : nothing,
        fully_sampled = get(d, "fully_sampled", nothing),
        acquisition_dim = haskey(d, "acquisition_dim") ? Int(d["acquisition_dim"]) : 2,
        approx_size_bytes = haskey(d, "approx_size_bytes") ? Int(d["approx_size_bytes"]) : nothing,
        sha256 = get(d, "sha256", nothing),
        location = _mridata_location(uuid),
        extra = extra,
    )
end

function _mridata_entries(path::AbstractString)
    isfile(path) || return DatasetEntry[]
    return DatasetEntry[_mridata_entry(d) for d in get(TOML.parsefile(path), "dataset", [])]
end

_parse_index(::MridataOrg, path) = _mridata_entries(path)

_catalog_entries(s::MridataOrg; offline::Bool = false) =
    _cached_index_entries(ensure_index(s; offline = offline), _mridata_entries)

# mridata accepts any UUID directly, even if not in the index.
_can_synthesize(::MridataOrg) = true

function _synthesize_entry(::MridataOrg, uuid::String)
    return DatasetEntry(; source = MRIDATA, id = uuid, name = uuid, location = _mridata_location(uuid))
end

# The scraped card carries per-dataset prose keys (matrix size, scanner model, protocol,
# TE/TR, institution, ...) that vary per card, so this is a representative
# set rather than an exhaustive one — `query` only `@warn`s on an unlisted key.
extra_schema(::MridataOrg) = Dict(
    "measured_field_strength_tesla" => "exact field strength where it differs from the nominal `field_strength`",
    "matrix_size" => "acquisition matrix, as scraped from the mridata.org card",
    "protocol_name" => "Protocol Name (0018,1030), as scraped",
    "institution" => "Institution Name (0008,0080), as scraped",
)
