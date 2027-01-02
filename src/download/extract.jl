# Write one file to an `IO`, given a function that returns byte ranges of the archive it is in.
#
# `read_range(first_byte, last_byte)` counts from 0 and includes both ends. It returns fewer bytes
# only where the archive ends. `update(n)` is told how many bytes are done.

const _ISSUES_URL = "https://github.com/hakkelt/MRITestData.jl/issues"

"""
    _extract(io, location, read_range, read_tail; update = Returns(nothing))

Write the archive member at `location` to `io`. `read_tail(n)` returns the last `n` bytes of the
archive and its size; only `.tar.xz` archives need it.
"""
function _extract(io::IO, loc::FileLocation, read_range, read_tail; update = Returns(nothing))
    size = something(loc.size)
    if loc.packing === TARXZ_MEMBER
        _extract_xz(io, loc.address, loc.offset, size, read_range, read_tail; update)
    elseif loc.packing === TARGZ_MEMBER
        ck = Zran.nearest_checkpoint(_checkpoints(loc), loc.offset)
        _inflate_member(io, ck, loc.offset - ck.unc_off, size, read_range; update)
    elseif loc.packing === ZIP_MEMBER && loc.deflated
        # The compressed bytes of a ZIP member are a DEFLATE stream of their own.
        ck = Zran.Checkpoint(loc.offset, 0, 0, 0x00, UInt8[])
        _inflate_member(io, ck, 0, size, read_range; update, stop = loc.offset + loc.stored_bytes)
    elseif loc.packing === ZIP_MEMBER
        _copy_range(io, read_range, loc.offset, size; update)
    else
        error("$(loc.address) is not an archive")
    end
    return nothing
end

# Copy `nbytes` bytes from `offset` on to the start of `io`, with several requests at a time.
function _copy_range(io::IO, read_range, offset::Int, nbytes::Int; update = Returns(nothing))
    # Blocks arrive in any order, and `seek` does not go past the end of an `IOBuffer`.
    truncate(io, nbytes)
    next, done = Ref(0), Ref(0)
    failure = Ref{Any}(nothing)
    requests = map(1:_PARALLEL_REQUESTS) do _
        @async while failure[] === nothing && next[] < nbytes
            start = next[]
            n = min(_BLOCK_BYTES, nbytes - start)
            next[] += n
            try
                bytes = read_range(offset + start, offset + start + n - 1)
                length(bytes) == n || error("the file ends after $(offset + start + length(bytes)) bytes")
                failure[] === nothing || break     # `io` may be closed
                seek(io, start)
                write(io, bytes)
                update(done[] += n)
            catch err
                failure[] === nothing && (failure[] = err)
            end
        end
    end
    try
        _wait_interruptibly(requests)
    catch err
        failure[] = err
        rethrow()
    end
    failure[] === nothing || throw(failure[])
    return nothing
end

# Wait for `tasks`. Julia throws the `InterruptException` of Ctrl-C in whichever task happens to run,
# which can be one that ignores it. Holding it back here except at one point of this loop is enough in
# scripts, but not always in the REPL, where a task of Downloads can still get it.
function _wait_interruptibly(tasks)
    return disable_sigint() do
        while !all(istaskdone, tasks)
            sleep(0.05)
            reenable_sigint(yield)
        end
    end
end

# ── DEFLATE streams (.tar.gz and ZIP) ────────────────────────────────────────────

# Checkpoint indexes of the `.tar.gz` archives used in this session.
const _CHECKPOINTS = Dict{String, Vector{Zran.Checkpoint}}()

# The indexes are lazy artifacts (see Artifacts.toml), downloaded on first use.
function _checkpoint_path(loc::FileLocation)
    dir = loc.access === SIGNED_URL ? artifact"fastmri_indexes" : artifact"cmrxrecon300_indexes"
    return joinpath(dir, replace(loc.address, r"\.(tar\.gz|tgz)$"i => "") * ".bin.gz")
end

function _checkpoints(loc::FileLocation)
    return lock(_SESSION_LOCK) do
        get!(_CHECKPOINTS, loc.address) do
            path = _checkpoint_path(loc)
            isfile(path) || error("the package has no index of $(loc.address) ($(path) is missing)")
            _, checkpoints = Zran.read_index(IOBuffer(transcode(CodecZlib.GzipDecompressor, read(path))))
            isempty(checkpoints) && error("the index of $(loc.address) is empty")
            return checkpoints
        end
    end
end

# Write `nbytes` bytes of a DEFLATE stream to `io`, from `skip` bytes after the checkpoint `ck` on.
# Compressed bytes are read up to `stop`. Only a block is in memory, as members can have 10 GB.
#
# A checkpoint with a wrong dictionary window decodes without an error from zlib, so the tar
# header in front of the member is decoded too and has to be valid for `nbytes`. This detects
# only damage that reaches the header, and a member closer than one tar block to its checkpoint
# is not checked.
function _inflate_member(
        io::IO, ck::Zran.Checkpoint, skip::Int, nbytes::Int, read_range;
        stop::Int = typemax(Int), update = Returns(nothing),
    )
    header = skip >= TarIO.BLOCK ? TarIO.BLOCK : 0
    state = Zran.ExtractState(ck; skip = skip - header, nbytes = header + nbytes)
    pos, written = ck.comp_off, 0
    while !Zran.extract_done(state) && pos < stop
        bytes = read_range(pos, min(pos + _BLOCK_BYTES, stop) - 1)
        isempty(bytes) && break
        Zran.extract_feed!(state, bytes)
        pos += length(bytes)
        out = state.out
        length(out) < header && continue
        if header > 0
            TarIO.header_matches(view(out, 1:header), nbytes) || error(
                "the archive index leads to corrupted data: no valid tar header in front of the " *
                    "file. Please report this at $(_ISSUES_URL)",
            )
        end
        written += write(io, view(out, (header + 1):length(out)))
        empty!(out)
        header = 0
        update(written)
    end
    written == nbytes || error("extracted $(written) bytes, expected $nbytes — the index may be stale")
    return nothing
end

# ── .tar.xz ──────────────────────────────────────────────────────────────────────

# First 12 bytes and block list of the `.tar.xz` archives used in this session.
const _XZ_BLOCKS = Dict{String, Tuple{Vector{UInt8}, Vector{XzIO.BlockRecord}}}()

function _xz_blocks(archive::AbstractString, read_range, read_tail)
    return lock(_SESSION_LOCK) do
        get!(_XZ_BLOCKS, archive) do
            footer, archive_size = read_tail(12)
            blocks = XzIO.parse_index(read_range(XzIO.index_range(archive_size, footer)...))
            return read_range(0, 11), blocks
        end
    end
end

# The blocks of an `.xz` file are compressed on their own, so only those that overlap the member
# are read.
function _extract_xz(
        io::IO, archive::AbstractString, offset::Int, size::Int, read_range, read_tail;
        update = Returns(nothing),
    )
    stream_header, blocks = _xz_blocks(archive, read_range, read_tail)
    done = 0
    for b in blocks
        lo = max(offset, b.stream_offset)
        hi = min(offset + size, b.stream_offset + b.uncompressed_size)
        lo < hi || continue
        raw = read_range(b.archive_offset, b.archive_offset + b.archive_size - 1)
        data = XzIO.decompress_block(stream_header, raw, b.unpadded_size, b.uncompressed_size)
        write(io, @view data[(lo - b.stream_offset + 1):(hi - b.stream_offset)])
        update(done += hi - lo)
    end
    done == size || error("found $done of $size bytes in $(archive) — the index may be stale")
    return nothing
end
