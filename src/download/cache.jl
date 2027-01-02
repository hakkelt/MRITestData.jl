# Layout of the download directory:
#   original/<source>/<id>.h5 or .mat   files as the provider serves them, never modified
#   ismrmrd/v<N>/<source>/<id>.h5       ISMRMRD files made from them
#   <name>.<random>.part               a file that is being written
# A file gets its name only when it is complete, so a file that exists can be used.
#
# Shared folders have the same layout. They are searched after the download directory, and nothing
# writes to them or deletes from them.

# Version of the code that makes ISMRMRD files: increase it whenever its output changes, so that
# files made by another version are not used.
const _ISMRMRD_VERSION = 2

# Write the file `dest` with `f(path)`, where `path` is a temporary name in the same folder. The
# name is random, because several processes may make the same file at the same time.
function _write_file(f, dest::AbstractString)
    mkpath(dirname(dest))
    tmp = string(dest, '.', basename(tempname(; cleanup = false)), ".part")
    try
        f(tmp)
        mv(tmp, dest; force = true)
    finally
        rm(tmp; force = true)
    end
    return dest
end

# The download directory. Before one is chosen (see `_require_download_path`), paths are those of
# the `:cache` setting.
function _download_root()
    root = !isempty(CACHE_DIR[]) ? CACHE_DIR[] : _SCRATCH_DIR[]
    isempty(root) && error("cache directory not initialised; is MRITestData loaded?")
    return root
end

# Folders that are read in addition to the download directory (see settings.jl).
const SHARED_DIRS = Ref{Vector{String}}(String[])

# Whether the environment variable `MRITESTDATA_OFFLINE` forbids the use of the network.
_offline_mode() = lowercase(get(ENV, "MRITESTDATA_OFFLINE", "")) in ("1", "true", "yes")

# Path of the original file below the directory of its source. Slashes in the id make
# subdirectories.
_cache_basename(e::DatasetEntry) = e.id * (e.file_format === :matlab_v73 ? ".mat" : ".h5")

"""
    cache_path(entry) -> String

The path where [`download_original`](@ref) stores the file of a dataset. The file may not exist.
"""
cache_path(e::DatasetEntry) = _original_path(e, _download_root())

_original_path(e::DatasetEntry, root::AbstractString) = joinpath(root, "original", String(e.source), _cache_basename(e))

# Where the ISMRMRD file made from the original of `e` is stored.
_ismrmrd_path(e::DatasetEntry, root::AbstractString = _download_root()) =
    joinpath(root, "ismrmrd", "v$(_ISMRMRD_VERSION)", String(e.source), e.id * ".h5")

# Where the calibration file that belongs to the original at `path` is stored.
function _calibration_path(path::AbstractString)
    base, extension = splitext(path)
    return string(base, "_calib", extension)
end

_original_paths(e::DatasetEntry, path::AbstractString = cache_path(e)) =
    e.calibration === nothing ? [path] : [path, _calibration_path(path)]

# Where the files of a dataset can be: paths of the original and of the ISMRMRD file made from it. New
# files go to the first place. A `dir` that the user gives for a single call has both files next to
# each other.
function _places(e::DatasetEntry, dir::Union{AbstractString, Nothing} = nothing)
    if dir !== nothing
        folder = abspath(expanduser(dir))
        made = joinpath(folder, "$(e.id)_ismrmrd_v$(_ISMRMRD_VERSION).h5")
        return [(; original = joinpath(folder, _cache_basename(e)), made)]
    end
    return [(; original = _original_path(e, root), made = _ismrmrd_path(e, root)) for root in [_download_root(); SHARED_DIRS[]]]
end

# Path of the original if all its files are there, else `nothing`.
function _stored_original(e::DatasetEntry, dir::Union{AbstractString, Nothing} = nothing)
    for place in _places(e, dir)
        all(isfile, _original_paths(e, place.original)) && return place.original
    end
    return nothing
end

# Path of an ISMRMRD file made before, unless its original has been replaced since. The original may
# have been deleted to save space.
function _stored_ismrmrd(e::DatasetEntry, dir::Union{AbstractString, Nothing} = nothing)
    for (; original, made) in _places(e, dir)
        isfile(made) && all(path -> !isfile(path) || mtime(path) <= mtime(made), _original_paths(e, original)) && return made
    end
    return nothing
end

_gigabytes(nbytes::Real) = "$(round(nbytes / 1.0e9; digits = 1)) GB"

# Free space of the file system that `path` is or will be on.
function _available_bytes(path::AbstractString)
    while !ispath(path) && dirname(path) != path
        path = dirname(path)
    end
    return Int(min(diskstat(path).available, typemax(Int)))
end

"""
    is_cached(entry) -> Bool

Whether the original of a dataset is in the download directory or in a shared folder, including the
calibration file if it has one.
"""
is_cached(e::DatasetEntry) = _stored_original(e) !== nothing

"""
    clear_cache(entry::DatasetEntry)
    clear_cache(source::Symbol)
    clear_cache(:all)

Delete the downloaded files of a dataset, of a source such as `:ocmr`, or of all sources, and the
ISMRMRD files made from them. Other files in the download directory stay, and so do files in shared
folders, also if a link in the download directory leads to them.
"""
function clear_cache(e::DatasetEntry)
    made = [joinpath(folder, String(e.source), e.id * ".h5") for folder in _ismrmrd_folders()]
    root = ispath(_download_root()) ? realpath(_download_root()) : _download_root()
    for path in [_original_paths(e); made]
        folder = dirname(path)
        isdir(folder) || continue
        startswith(realpath(folder), root) || continue
        rm(path; force = true)
        # Parts of this file that an interrupted process left behind.
        for name in readdir(dirname(path))
            startswith(name, basename(path) * ".") && endswith(name, ".part") && rm(joinpath(dirname(path), name); force = true)
        end
    end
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
