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

# Where the calibration file that belongs to the original at `path` is stored.
function _calibration_path(path::AbstractString)
    base, extension = splitext(path)
    return string(base, "_calib", extension)
end

function _original_paths(e::DatasetEntry)
    path = cache_path(e)
    return e.calibration === nothing ? [path] : [path, _calibration_path(path)]
end

"""
    is_cached(entry) -> Bool

Whether the original of a dataset has been downloaded, including the calibration file if it has one.
"""
is_cached(e::DatasetEntry) = all(isfile, _original_paths(e))

"""
    clear_cache(entry::DatasetEntry)
    clear_cache(source::Symbol)
    clear_cache(:all)

Delete the downloaded files of a dataset, of a source such as `:ocmr`, or of all sources, and the
ISMRMRD files made from them. Other files in the download directory stay.
"""
function clear_cache(e::DatasetEntry)
    made = [joinpath(folder, String(e.source), e.id * ".h5") for folder in _ismrmrd_folders()]
    foreach(path -> rm(path; force = true), [_original_paths(e); made])
    return nothing
end

function clear_cache(source::Symbol)
    names = source === :all ? [s.name for s in _SOURCES] : [_source(source).name]
    for name in names, folder in [joinpath(_download_root(), "original"); _ismrmrd_folders()]
        rm(joinpath(folder, String(name)); recursive = true, force = true)
    end
    return nothing
end

# The folders of all versions of the code that makes ISMRMRD files.
function _ismrmrd_folders()
    parent = joinpath(_download_root(), "ismrmrd")
    return isdir(parent) ? readdir(parent; join = true) : String[]
end
