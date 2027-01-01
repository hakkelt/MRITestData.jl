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

# Write the file at `location` to `dest`. The bytes go to `<dest>.part`, which is renamed when it
# is complete.
function _fetch_file(loc::FileLocation, dest::AbstractString; progress::Bool, desc::AbstractString)
    reader = ArchiveReader(loc)
    read_range = (first_byte, last_byte) -> _read_range(reader, first_byte, last_byte)
    mkpath(dirname(dest))
    tmp = dest * ".part"
    try
        open(tmp, "w") do io
            if loc.packing !== WHOLE_FILE
                _with_progress(something(loc.size), desc; progress) do update
                    _extract(io, loc, read_range, n -> _read_tail(reader, n); update)
                end
                return
            end
            url = _part_url!(reader, 1)
            ranges, total = _probe_url(url)
            if ranges
                _with_progress(update -> _copy_range(io, read_range, 0, total; update), total, desc; progress)
            else
                Downloads.download(url, io)
            end
        end
    catch
        rm(tmp; force = true)
        rethrow()
    end
    mv(tmp, dest; force = true)
    return dest
end

"""
    download_original(x; path=nothing, force=false, progress=true, max_bytes=nothing) -> String

Download the file of `x` (a [`DatasetEntry`](@ref) or [`DatasetHandle`](@ref)) as the provider
serves it, and return its path. It may be an ISMRMRD file, a MATLAB file or an HDF5 file with the
layout of fastMRI, see `entry.file_format`; use [`ismrmrd_file`](@ref) to get an ISMRMRD file of any
dataset. A file that is already there is not downloaded again.

Files go to the directory chosen with [`set_download_path!`](@ref). Before one is chosen, this
function throws unless `path` is given.

- `path`: download into this directory instead.
- `force`: download again even if the file exists.
- `progress`: show a progress bar.
- `max_bytes`: throw if the file is larger than this.

Only the requested file is transferred, also when the provider has it inside a large archive.
Requests that fail for a temporary reason are repeated. A CMRxRecon-300 dataset has a second file
with calibration lines, which is stored next to the first with `_calib` added to its name.
"""
function download_original(
        e::DatasetEntry;
        path::Union{AbstractString, Nothing} = nothing,
        force::Bool = false,
        progress::Bool = true,
        max_bytes::Union{Integer, Nothing} = nothing,
    )
    path === nothing && _require_download_path()
    e.calibration === nothing || download_original(_calibration_entry(e); path, force, progress, max_bytes)
    dest = path === nothing ? cache_path(e) : joinpath(abspath(path), _cache_basename(e))
    isfile(dest) && !force && return dest
    if max_bytes !== nothing && something(e.approx_size_bytes, 0) > max_bytes
        error(
            "dataset $(e.id) is ~$(e.approx_size_bytes) bytes, exceeding max_bytes=$(max_bytes); " *
                "raise max_bytes or set it to `nothing` to download anyway.",
        )
    end
    return _fetch_file(e.location, dest; progress, desc = "Downloading $(e.name) ")
end
download_original(h::DatasetHandle; kwargs...) = download_original(h.entry; kwargs...)

# The separate calibration file of an entry, as an entry of its own to download.
_calibration_entry(e::DatasetEntry) = _with(
    e; id = string(e.id, "_calib"), name = string(e.name, " (calibration)"),
    location = e.calibration, calibration = nothing, approx_size_bytes = e.calibration.size,
)
