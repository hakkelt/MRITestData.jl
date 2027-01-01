# Download the file of a catalog entry.

"""Stream the SHA-256 of a file as a lowercase hex string."""
function _sha256_hex(path::AbstractString)
    return open(path, "r") do io
        return bytes2hex(sha256(io))
    end
end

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
    download_dataset(x; path=nothing, force=false, verify=true, progress=true, max_bytes=nothing) -> String

Download the dataset for `x` (a [`DatasetEntry`](@ref) or [`DatasetHandle`](@ref))
into the cache and return its path. If already cached (see [`is_cached`](@ref)) the
cached path is returned without re-downloading unless `force=true`.

A download destination must be configured with [`set_download_path!`](@ref) first;
until then this throws. Passing `path` is the exception — see below.

- `path`: download into this directory instead of the configured cache and return the
  file path there. Works even when no default download path has been set. The file is
  reused on a later call if it is already present (unless `force=true`); no `.meta.toml`
  freshness tracking is done for an explicit `path`.
- `verify`: when the entry pins a `sha256`, verify the download against it.
- `progress`: show a `ProgressMeter` bar (set `false` to opt out).
- `max_bytes`: if the entry's `approx_size_bytes` exceeds this, error before
  downloading. Use this in tests/CI to avoid pulling large files by accident.

The download goes to `<path>.part` and is atomically renamed on success; a sidecar
`.meta.toml` records the url, size and computed checksum.

Only the requested file is transferred, also when the provider has it inside a large archive.
Requests that fail for a temporary reason are repeated.
"""
function download_dataset(
        e::DatasetEntry;
        path::Union{AbstractString, Nothing} = nothing,
        force::Bool = false,
        verify::Bool = true,
        progress::Bool = true,
        max_bytes::Union{Integer, Nothing} = nothing,
    )
    if path === nothing
        _require_download_path()
        dest = cache_path(e)
        already = !force && is_cached(e)
    else
        dir = abspath(String(path))
        mkpath(dir)
        dest = joinpath(dir, _cache_basename(e))
        already = !force && isfile(dest)
    end
    if already
        return dest
    end

    if max_bytes !== nothing && e.approx_size_bytes !== nothing && e.approx_size_bytes > max_bytes
        error(
            "dataset $(e.id) is ~$(e.approx_size_bytes) bytes, exceeding max_bytes=$(max_bytes); " *
                "raise max_bytes or set it to `nothing` to download anyway.",
        )
    end

    _fetch_file(e.location, dest; progress, desc = "Downloading $(e.name) ")
    digest = _sha256_hex(dest)
    if verify && e.sha256 !== nothing && digest != e.sha256
        rm(dest; force = true)
        error("checksum mismatch for $(e.id):\n  expected $(e.sha256)\n  got      $(digest)")
    end
    _record_download(e, dest, digest)
    return dest
end
download_dataset(h::DatasetHandle; kwargs...) = download_dataset(h.entry; kwargs...)
