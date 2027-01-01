# mridata.org catalog. Entries come from the table that `scripts/update_catalogs.jl` writes
# from mridata.org/list. See index_cache.jl for where the file comes from.

"""Base URL pattern for mridata.org downloads (ISMRMRD `.h5` by UUID)."""
mridata_url(uuid::AbstractString) = "http://mridata.org/download/$(uuid)"

_mridata_location(uuid) = FileLocation(mridata_url(uuid); access = REDIRECTING_URL)

const _BUNDLED_MRIDATA_INDEX = normpath(joinpath(@__DIR__, "..", "..", "data", "mridata_index.toml"))
_bundled_index_path(::MridataOrg) = _BUNDLED_MRIDATA_INDEX

function _mridata_entry(d::AbstractDict)
    known = intersect(keys(d), String.(fieldnames(DatasetEntry)))
    fields = Dict{Symbol, Any}(Symbol(k) => d[k] for k in known)
    for k in (:anatomy, :vendor, :trajectory, :echo_type)
        haskey(fields, k) && (fields[k] = Symbol(fields[k]))
    end
    for k in (:matrix_size, :fov_mm)
        haskey(fields, k) && (fields[k] = Tuple(fields[k]))
    end
    uuid = String(d["id"])
    return DatasetEntry(;
        source = MRIDATA, name = uuid, location = _mridata_location(uuid),
        extra = [k => String(v) for (k, v) in d if !(k in known)], fields...,
    )
end

function _mridata_entries(path::AbstractString)
    isfile(path) || return DatasetEntry[]
    return DatasetEntry[_mridata_entry(d) for d in get(TOML.parsefile(path), "dataset", [])]
end

_parse_index(::MridataOrg, path) = _mridata_entries(path)

_catalog_entries(s::MridataOrg; offline::Bool = false) =
    _cached_index_entries(ensure_index(s; offline = offline), _mridata_entries)


extra_schema(::MridataOrg) = Dict(
    "project" => "project that the dataset was uploaded to",
    "coil_name" => "receive coil",
    "contrasts" => "number of contrasts, e.g. echoes",
    "repetitions" => "number of repetitions",
    "upload_date" => "date of the upload",
)
