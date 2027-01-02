# Download the file of a catalog entry.

# Run `f(update)` with a progress bar over `total` bytes, where `update(n)` reports how many
# are done.
function _with_progress(f, total::Int, desc::AbstractString; progress::Bool)
    progress || return f(Returns(nothing))
    bar = ProgressMeter.Progress(total; desc = String(desc), dt = 0.2)
    try
        return f(n -> ProgressMeter.update!(bar, min(n, total)))
    finally
        ProgressMeter.finish!(bar)
    end
end

# Write the file at `location` to `dest`.
function _fetch_file(loc::FileLocation, dest::AbstractString; progress::Bool, desc::AbstractString)
    reader = ArchiveReader(loc)
    read_range = (first_byte, last_byte) -> _read_range(reader, first_byte, last_byte)
    return _write_file(dest) do tmp
        open(tmp, "w") do io
            if loc.packing !== WHOLE_FILE
                _with_progress(something(loc.size), desc; progress) do update
                    _extract(io, loc, read_range, n -> _read_tail(reader, n); update)
                end
                return
            end
            url = _part_url!(reader, 1)
            ranges, total = _probe_url(url)
            if ranges && total > 0
                _with_progress(update -> _copy_range(io, read_range, 0, total; update), total, desc; progress)
            else
                Downloads.download(url, io)
            end
        end
    end
end

"""
    download_original(entry; dir=nothing, force=false, progress=true, max_bytes=nothing) -> String

Download the file of a dataset as the provider serves it, and return its path. It may be an ISMRMRD
file, a MATLAB file or an HDF5 file with the layout of fastMRI, see `entry.file_format`; use
[`ismrmrd_file`](@ref) to get an ISMRMRD file of any dataset. A file that is already there is not downloaded again.

Files go to the directory chosen with [`set_download_path!`](@ref). Before one is chosen, this
function throws unless `dir` is given.

- `dir`: download into this directory instead.
- `force`: download again even if the file exists.
- `progress`: show a progress bar.
- `max_bytes`: throw if there is more than this to download.

The first download from a source shows where its terms of use are.

Only the requested file is transferred, also when the provider has it inside a large archive.
Requests that fail for a temporary reason are repeated. A CMRxRecon-300 dataset has a second file
with calibration lines, which is stored next to the first with `_calib` added to its name.
"""
function download_original(
        e::DatasetEntry;
        dir::Union{AbstractString, Nothing} = nothing,
        force::Bool = false,
        progress::Bool = true,
        max_bytes::Union{Integer, Nothing} = nothing,
    )
    dir === nothing && _require_download_path()
    dest = dir === nothing ? cache_path(e) : joinpath(abspath(expanduser(dir)), _cache_basename(e))
    files = Pair{String, FileLocation}[dest => e.location]
    e.calibration === nothing || push!(files, _calibration_path(dest) => e.calibration)
    force || filter!(file -> !isfile(first(file)), files)
    isempty(files) && return dest

    nbytes = sum(((_, location),) -> something(location.size, e.size_bytes, 0), files)
    if max_bytes !== nothing && nbytes > max_bytes
        error(
            "dataset $(e.id) has $(nbytes) bytes to download, exceeding max_bytes=$(max_bytes); " *
                "raise max_bytes or set it to `nothing` to download anyway.",
        )
    end
    _show_terms(e.source)
    for (path, location) in files
        _fetch_file(location, path; progress, desc = "Downloading $(path == dest ? e.name : e.name * " (calibration)") ")
    end
    return dest
end
