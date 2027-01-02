# Download the file of a catalog entry.

# Run `f(update)` with a progress bar over `total` bytes, where `update(n)` reports how many
# are done.
function _with_progress(f, total::Int, desc::AbstractString; progress::Bool)
    progress || return f(Returns(nothing))
    bar = ProgressMeter.Progress(max(total, 1); desc = String(desc), dt = 0.2)
    try
        return f(n -> ProgressMeter.update!(bar, min(n, total)))
    finally
        ProgressMeter.finish!(bar)
    end
end

# Write the file at `loc` to `dest`. `update(n)` is told how many bytes are done. `expected` is the size
# that the catalog states.
function _fetch_file(
        loc::FileLocation, dest::AbstractString;
        reader::ArchiveReader = ArchiveReader(loc), update = Returns(nothing), expected::Union{Int, Nothing} = loc.size,
    )
    read_range = (first_byte, last_byte) -> _read_range(reader, first_byte, last_byte)
    return _write_file(dest) do tmp
        total = something(loc.size, 0)
        open(tmp, "w") do io
            if loc.packing !== WHOLE_FILE
                _extract(io, loc, read_range, n -> _read_tail(reader, n); update)
                return
            end
            url = _part_url!(reader, 1)
            ranges, total = _probe_url(url)
            if ranges && total > 0
                _copy_range(io, read_range, 0, total; update)
            else
                Downloads.download(url, io)
            end
        end
        nbytes = filesize(tmp)
        total in (0, nbytes) || error("received $(nbytes) of $(total) bytes of $(loc.address)")
        expected in (nothing, nbytes) ||
            @warn "$(loc.address) has $(nbytes) bytes, and $(expected) according to the catalog. The provider may have replaced it."
    end
end

# Path of the original of `e`, and the files that have to be downloaded for it.
function _missing_files(e::DatasetEntry, dir::Union{AbstractString, Nothing}, force::Bool)
    stored = force ? nothing : _stored_original(e, dir)
    stored === nothing || return stored, Pair{String, FileLocation}[]
    path = first(_places(e, dir)).original
    files = Pair{String, FileLocation}[path => e.location]
    e.calibration === nothing || push!(files, _calibration_path(path) => e.calibration)
    force || filter!(file -> !isfile(first(file)), files)
    return path, files
end

_nbytes(e::DatasetEntry, files) = sum(((_, loc),) -> something(loc.size, e.size_bytes, 0), files; init = 0)

# Throw if `nbytes` bytes of `entries` cannot or must not be downloaded to `path`.
function _check_download(
        entries::AbstractVector{DatasetEntry}, nbytes::Int, path::AbstractString;
        dir::Union{AbstractString, Nothing}, max_bytes::Union{Integer, Nothing},
    )
    e = first(entries)
    if _offline_mode()
        more = length(entries) > 1 ? " and $(length(entries) - 1) more are" : " is"
        folders = dir === nothing ? [_download_root(); SHARED_DIRS[]] : [dir]
        error(
            "$(e.source):$(e.id)$(more) not on disk, and MRITESTDATA_OFFLINE forbids downloads. " *
                "Download on a computer with a network first. Searched: $(join(folders, ", "))",
        )
    end
    dir === nothing && _require_download_path()
    max_bytes !== nothing && nbytes > max_bytes &&
        error("there are $(nbytes) bytes to download, more than max_bytes = $(max_bytes)")
    available = _available_bytes(path)
    nbytes > available && error(
        "there are $(_gigabytes(nbytes)) to download, and $(_gigabytes(available)) free at $(dirname(path))",
    )
    foreach(_show_terms, unique(e.source for e in entries))
    return nothing
end

"""
    download_original(entry; dir=nothing, force=false, progress=true, max_bytes=nothing) -> String
    download_original(entries; ntasks=$(_PARALLEL_FILES), kwargs...) -> Vector{String}

Download the file of a dataset as the provider serves it, and return its path. It may be an ISMRMRD
file, a MATLAB file or an HDF5 file with the layout of fastMRI, see `entry.file_format`; use
[`ismrmrd_file`](@ref) to get an ISMRMRD file of any dataset. A file that is already there, or in a
shared folder (see [`set_shared_paths!`](@ref)), is not downloaded again.

Files go to the directory chosen with [`set_download_path!`](@ref). Before one is chosen, this
function throws unless `dir` is given.

- `dir`: download into this directory instead, and look for the file only there.
- `force`: download again even if the file exists.
- `progress`: show a progress bar.
- `max_bytes`: throw if there is more than this to download.

Given a vector of entries, this downloads `ntasks` files at a time. A dataset that fails does not stop
the others; at the end, a [`BatchError`](@ref) lists those that failed. Calling the function again
downloads only what is missing. To get a whole archive, such as a batch of fastMRI, select its
datasets, see [`list_archives`](@ref):

```julia
download_original(find_datasets(archive = "knee_multicoil_val.tar.xz"))
```

The first download from a source shows where its terms of use are.

Only the requested files are transferred, also when the provider has them inside a large archive.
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
    path, files = _missing_files(e, dir, force)
    isempty(files) && return path
    nbytes = _nbytes(e, files)
    _check_download([e], nbytes, path; dir, max_bytes)
    _with_progress(nbytes, "Downloading $(e.name) "; progress) do update
        before = 0
        for (dest, loc) in files
            _fetch_file(loc, dest; update = n -> update(before + n), expected = something(loc.size, e.size_bytes, Some(nothing)))
            before += filesize(dest)
        end
    end
    return path
end

download_original(
    entries::AbstractVector{DatasetEntry}; dir::Union{AbstractString, Nothing} = nothing, force::Bool = false, kwargs...,
) = _batch((_, path) -> path, entries, [_missing_files(e, dir, force) for e in entries]; dir, kwargs...)
