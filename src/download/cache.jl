# Layout of the download directory:
#   original/<source>/<id>.h5 or .mat   files as the provider serves them, never modified
#   ismrmrd/v<N>/<source>/<id>.h5       ISMRMRD files made from them
# A file gets its name only when it is complete, so a file that exists can be used.

# Version of the code that makes ISMRMRD files: increase it whenever its output changes, so that
# files made by another version are not used.
const _ISMRMRD_VERSION = 1

# The download directory. Before one is chosen (see `_require_download_path`), paths are those of
# the `:cache` setting.
function _download_root()
    root = !isempty(CACHE_DIR[]) ? CACHE_DIR[] : _SCRATCH_DIR[]
    isempty(root) && error("cache directory not initialised; is MRITestData loaded?")
    return root
end

# Path of the original file below the directory of its source. Slashes in the id make
# subdirectories.
_cache_basename(e::DatasetEntry) = e.id * (e.file_format === :matlab_v73 ? ".mat" : ".h5")

"""
    cache_path(entry) -> String

The path where [`download_original`](@ref) stores the file of a dataset. The file may not exist.
"""
cache_path(e::DatasetEntry) = joinpath(_download_root(), "original", String(e.source), _cache_basename(e))

# Where the ISMRMRD file made from the original of `e` is stored.
_ismrmrd_path(e::DatasetEntry) =
    joinpath(_download_root(), "ismrmrd", "v$(_ISMRMRD_VERSION)", String(e.source), e.id * ".h5")

"""
    is_cached(entry) -> Bool

Whether the original file of a dataset has been downloaded.
"""
is_cached(e::DatasetEntry) = isfile(cache_path(e))

"""
    clear_cache(; source = nothing)

Delete the downloaded files and the ISMRMRD files made from them, of every source or of the given
one. These are the folders `original/<source>` and `ismrmrd/*/<source>` in the download
directory.
"""
function clear_cache(; source::Union{Symbol, Nothing} = nothing)
    root = _download_root()
    versions = joinpath(root, "ismrmrd")
    parents = [joinpath(root, "original"); isdir(versions) ? readdir(versions; join = true) : String[]]
    names = source === nothing ? [s.name for s in _SOURCES] : [_source(source).name]
    for name in names, parent in parents
        rm(joinpath(parent, String(name)); recursive = true, force = true)
    end
    return nothing
end
