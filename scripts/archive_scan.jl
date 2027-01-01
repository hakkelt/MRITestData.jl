# One forward pass over a `.tar.gz` archive: `TarScanner` lists the members, and `ScanState`
# records the checkpoints from which `MRITestData.Zran` later extracts single members. Both take
# their input in chunks of any size, so an archive can be indexed while it is downloaded.

module ArchiveScan

using MRITestData.TarIO: BLOCK, _cstr, _tarnum
using MRITestData.Zran:
    Checkpoint, WINDOW_SIZE, ZStream, Z_BUF_ERROR, Z_OK, Z_STREAM_END, _INDEX_MAGIC, _inflate!,
    _inflate_end!, _inflate_init!

# `inflate` stops at the next DEFLATE block boundary.
const Z_BLOCK = Cint(5)
# windowBits argument that detects a gzip or zlib header.
const WBITS_AUTO = Cint(47)

# ── Checkpoints ────────────────────────────────────────────────
"""
    ScanState(interval; on_output)

Push-style driver for a single forward pass over a gzip stream. Feed compressed bytes
with [`scan_feed!`](@ref); every decompressed chunk is handed to `on_output(buf, n)`
(for tar parsing), and a [`Checkpoint`](@ref) is captured at the first DEFLATE block
boundary at or after each `interval` compressed bytes. Finish with [`scan_finish!`](@ref).
"""
mutable struct ScanState
    const s::ZStream
    const win::Vector{UInt8}     # rolling 32 KiB of decompressed output (the first `winlen` bytes)
    winlen::Int
    consumed_before::Int   # total_in when the current input buffer was installed
    prev_tail::UInt8       # last byte of the previously fed chunk
    have_tail::Bool
    # Descriptor of the last block boundary at or before the start of the chunk currently being
    # handed to `on_output`. A `scan_capture!` from inside `on_output` records a checkpoint
    # here.
    cb_comp_off::Int
    cb_unc_off::Int
    cb_bits::Int
    cb_prev_byte::UInt8
    # The 32 KiB before `cb_unc_off`. `win` cannot stand in for it: a DEFLATE block may span
    # several output chunks, and `win` has then rolled past the boundary.
    const cb_window::Vector{UInt8}
    const checkpoints::Vector{Checkpoint}
    on_output::Function
    const outbuf::Vector{UInt8}
end

function ScanState(; on_output::Function = (buf, n) -> nothing)
    s = _inflate_init!(ZStream(), WBITS_AUTO)
    # The initial chunk-start boundary is the stream start: comp_off 0, unc_off 0, no
    # window. A capture here yields a "gzip-start" checkpoint (see ExtractState).
    return ScanState(
        s, zeros(UInt8, WINDOW_SIZE), 0, 0, 0x00, false,
        0, 0, 0, 0x00, UInt8[], Checkpoint[], on_output, Vector{UInt8}(undef, 1 << 18),
    )
end

"""
    scan_capture!(st::ScanState)

Record a [`Checkpoint`](@ref) at the last block boundary at or before the chunk currently
being processed (call only from within `on_output`). Used to place a checkpoint just before a
file of interest; repeated calls at the same boundary are coalesced.
"""
function scan_capture!(st::ScanState)
    isempty(st.checkpoints) || st.checkpoints[end].comp_off != st.cb_comp_off || return
    push!(
        st.checkpoints,
        Checkpoint(st.cb_comp_off, st.cb_unc_off, st.cb_bits, st.cb_prev_byte, copy(st.cb_window)),
    )
    return
end

# Roll the trailing 32 KiB window forward with `n` freshly produced output bytes.
function _roll_window!(st::ScanState, n::Int)
    n <= 0 && return
    if n >= WINDOW_SIZE
        copyto!(st.win, 1, st.outbuf, n - WINDOW_SIZE + 1, WINDOW_SIZE)
        st.winlen = WINDOW_SIZE
    else
        keep = min(st.winlen, WINDOW_SIZE - n)
        keep > 0 && copyto!(st.win, 1, st.win, st.winlen - keep + 1, keep)
        copyto!(st.win, keep + 1, st.outbuf, 1, n)
        st.winlen = keep + n
    end
    return
end

"""
    scan_feed!(st::ScanState, bytes) -> Bool

Push compressed `bytes` into the scan. Returns `true` once the stream end is reached.
"""
function scan_feed!(st::ScanState, bytes::AbstractVector{UInt8})
    isempty(bytes) && return false
    buf = bytes isa Vector{UInt8} ? bytes : Vector{UInt8}(bytes)
    st.consumed_before = Int(st.s.total_in)
    finished = false
    GC.@preserve buf begin
        st.s.next_in = pointer(buf)
        st.s.avail_in = Cuint(length(buf))
        while st.s.avail_in > 0
            GC.@preserve st begin
                st.s.next_out = pointer(st.outbuf)
                st.s.avail_out = Cuint(length(st.outbuf))
                ret = _inflate!(st.s, Z_BLOCK)
                produced = length(st.outbuf) - Int(st.s.avail_out)
                # `on_output` sees this chunk while cb_* still describe the last boundary
                # before it, so a `scan_capture!` from inside it records that boundary.
                if produced > 0
                    st.on_output(st.outbuf, produced)
                    _roll_window!(st, produced)
                end
                if ret == Z_STREAM_END
                    finished = true
                    break
                end
                (ret == Z_OK || ret == Z_BUF_ERROR) ||
                    error("inflate failed during scan (code $ret)")
                # Now at a block boundary: it is the last one before the next chunk (a
                # non-final boundary; the final one carries bit 64).
                if (st.s.data_type & 128) != 0 && (st.s.data_type & 64) == 0
                    consumed_in_chunk = Int(st.s.total_in) - st.consumed_before
                    prev = consumed_in_chunk >= 1 ? buf[consumed_in_chunk] :
                        (st.have_tail ? st.prev_tail : 0x00)
                    st.cb_comp_off = Int(st.s.total_in)
                    st.cb_unc_off = Int(st.s.total_out)
                    st.cb_bits = Int(st.s.data_type & 7)
                    st.cb_prev_byte = prev
                    resize!(st.cb_window, st.winlen)
                    copyto!(st.cb_window, 1, st.win, 1, st.winlen)
                end
                ret == Z_BUF_ERROR && st.s.avail_out == length(st.outbuf) && break
            end
        end
        if length(buf) > 0
            st.prev_tail = buf[end]
            st.have_tail = true
        end
    end
    return finished
end

"""
    scan_finish!(st::ScanState) -> Vector{Checkpoint}

Release the inflate state and return the captured checkpoints.
"""
function scan_finish!(st::ScanState)
    _inflate_end!(st.s)
    return st.checkpoints
end

"""
    write_index(io, interval, checkpoints)

Serialise `checkpoints` (captured with `interval` compressed-byte spacing) to `io`.
"""
function write_index(io::IO, interval::Integer, checkpoints::AbstractVector{Checkpoint})
    write(io, _INDEX_MAGIC)
    write(io, Int64(interval))
    write(io, Int64(length(checkpoints)))
    for c in checkpoints
        write(io, Int64(c.comp_off), Int64(c.unc_off), Int32(c.bits), c.prev_byte)
        write(io, Int32(length(c.window)))
        write(io, c.window)
    end
    return nothing
end

# ── Tar members ──────────────────────────────────────────────────────────────────
# GNU (`L`) and PAX (`x`) long-name records are resolved, so that paths longer than 100 bytes are
# reported in full. Directories and other records without a payload of interest are skipped.

"""
    TarMember(path, data_offset, size)

A regular-file entry: `data_offset` is the member payload's offset in the uncompressed
tar stream (i.e. the byte just past its 512-byte header) and `size` is its byte length.
"""
struct TarMember
    path::String
    data_offset::Int
    size::Int
end

@enum _State NEED_HEADER COLLECT_META SKIP_DATA

"""
    TarScanner(on_member)

Push-style tar reader. Feed decompressed bytes with [`feed!`](@ref); `on_member` is
called with a [`TarMember`](@ref) for each regular file, in archive order.
"""
mutable struct TarScanner
    const buf::Vector{UInt8}     # unconsumed bytes
    base::Int              # uncompressed offset of buf[1] (0-based)
    state::_State
    meta_kind::Symbol      # :longname (GNU L) or :pax (x) while in COLLECT_META
    meta_need::Int         # padded bytes of the metadata member still to collect
    meta_raw::Vector{UInt8}
    skip_need::Int         # padded file-data bytes still to skip
    pending_path::Union{Nothing, String}   # name override from a preceding L/x record
    const on_member::Function
end

TarScanner(on_member::Function) =
    TarScanner(UInt8[], 0, NEED_HEADER, :none, 0, UInt8[], 0, nothing, on_member)

_pad(n::Integer) = cld(Int(n), BLOCK) * BLOCK

# Trim leading consumed bytes from buf, advancing base. Called after each consume so buf
# never grows unbounded (it holds at most one header/metadata member plus a feed chunk).
function _drop!(ts::TarScanner, n::Int)
    n <= 0 && return
    deleteat!(ts.buf, 1:n)
    ts.base += n
    return
end

# Parse a 512-byte header. Returns (path, size, typeflag) or nothing for a zero block.
function _parse_header(h::AbstractVector{UInt8})
    all(==(0x00), h) && return nothing
    name = _cstr(@view h[1:100])
    size = _tarnum(@view h[125:136])
    typeflag = Char(h[157])
    prefix = _cstr(@view h[346:500])
    path = isempty(prefix) ? name : string(prefix, "/", name)
    return path, size, typeflag
end

# Pull "path=" from a PAX extended-header payload (records: "<len> key=value\n").
function _pax_path(raw::AbstractVector{UInt8})
    s = String(copy(raw))
    for m in eachmatch(r"\d+ ([^=]+)=([^\n]*)\n", s)
        key = m.captures[1]
        (key === nothing || String(key) != "path") && continue
        val = m.captures[2]
        return val === nothing ? "" : String(val)
    end
    return nothing
end

"""
    feed!(ts::TarScanner, bytes, n)

Push the first `n` bytes of `bytes` (decompressed tar data) into the scanner.
"""
function feed!(ts::TarScanner, bytes::AbstractVector{UInt8}, n::Integer = length(bytes))
    n > 0 && append!(ts.buf, view(bytes, 1:Int(n)))
    while true
        if ts.state == SKIP_DATA
            drop = min(ts.skip_need, length(ts.buf))
            _drop!(ts, drop)
            ts.skip_need -= drop
            ts.skip_need == 0 && (ts.state = NEED_HEADER)
            ts.skip_need == 0 || return
        elseif ts.state == COLLECT_META
            take = min(ts.meta_need, length(ts.buf))
            # keep only the real (unpadded) metadata content we still want
            append!(ts.meta_raw, view(ts.buf, 1:take))
            _drop!(ts, take)
            ts.meta_need -= take
            ts.meta_need == 0 || return
            if ts.meta_kind == :longname
                ts.pending_path = _cstr(ts.meta_raw)
            else
                p = _pax_path(ts.meta_raw)
                p === nothing || (ts.pending_path = p)
            end
            ts.meta_raw = UInt8[]
            ts.state = NEED_HEADER
        else # NEED_HEADER
            length(ts.buf) < BLOCK && return
            hdr = _parse_header(@view ts.buf[1:BLOCK])
            header_off = ts.base
            _drop!(ts, BLOCK)
            if hdr === nothing
                continue   # zero block (end-of-archive padding); keep draining
            end
            path, size, typeflag = hdr
            if typeflag == 'L'
                # GNU long name: collect the padded data block; _cstr trims the padding.
                ts.state = COLLECT_META; ts.meta_kind = :longname
                ts.meta_need = _pad(size); ts.meta_raw = UInt8[]
            elseif typeflag == 'x' || typeflag == 'g'
                ts.state = COLLECT_META; ts.meta_kind = :pax
                ts.meta_need = _pad(size); ts.meta_raw = UInt8[]
            elseif typeflag == '0' || typeflag == '\0'
                pend = ts.pending_path
                full = pend === nothing ? path : pend
                ts.pending_path = nothing
                ts.on_member(TarMember(full, header_off + BLOCK, size))
                ts.skip_need = _pad(size)
                ts.state = SKIP_DATA
                ts.skip_need == 0 && (ts.state = NEED_HEADER)
            else
                # directory / symlink / other: no payload of interest, skip its data
                ts.pending_path = nothing
                ts.skip_need = _pad(size)
                ts.state = ts.skip_need == 0 ? NEED_HEADER : SKIP_DATA
            end
        end
    end
    return
end

end # module ArchiveScan
