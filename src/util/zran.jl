# zlib random access (zran) for gzip streams.
#
# A `.tar.gz` is a single continuous DEFLATE stream, so an individual member cannot be
# inflated in isolation the way a ZIP entry can. The zran technique (Mark Adler's
# zran.c) works around this: a one-time pass over the stream records periodic
# *checkpoints* — at each, the exact (compressed, uncompressed) byte offsets plus the
# 32 KiB sliding-window dictionary needed to resume inflation from that point. Given a
# checkpoint, a raw-DEFLATE decoder can be primed (`inflateSetDictionary`, plus
# `inflatePrime` for the sub-byte bit offset) and fed compressed bytes starting at the
# checkpoint, so a single member is recovered by an HTTP range request rather than a
# full download.
#
# `ExtractState` decodes from one checkpoint. It takes compressed bytes in chunks of any size,
# which suits a network stream that spans archive fragments. `scripts/archive_scan.jl` has the
# pass that records the checkpoints and writes the index.

module Zran

using Zlib_jll: libz

# Internal module — all names are referenced qualified (e.g. `Zran.ScanState`), so nothing
# is exported (keeps these out of the package's documented public API).

# zlib return codes / flush modes we use.
const Z_OK = Cint(0)
const Z_STREAM_END = Cint(1)
const Z_BUF_ERROR = Cint(-5)
const Z_NO_FLUSH = Cint(0)

# windowBits argument that selects a raw DEFLATE stream with no header.
const WBITS_RAW = Cint(-15)

const WINDOW_SIZE = 32768   # DEFLATE's maximum back-reference distance.

# ── z_stream and libz ccall wrappers ────────────────────────────────────────────
# Field order/types mirror zlib.h's z_stream on an LP64 platform; sizeof must equal
# the C struct (verified 112 bytes against zlib 1.3.1) or inflateInit2_ rejects it.
mutable struct ZStream
    next_in::Ptr{UInt8}
    avail_in::Cuint
    total_in::Culong
    next_out::Ptr{UInt8}
    avail_out::Cuint
    total_out::Culong
    msg::Ptr{UInt8}
    state::Ptr{Cvoid}
    zalloc::Ptr{Cvoid}
    zfree::Ptr{Cvoid}
    opaque::Ptr{Cvoid}
    data_type::Cint
    adler::Culong
    reserved::Culong
end
ZStream() = ZStream(C_NULL, 0, 0, C_NULL, 0, 0, C_NULL, C_NULL, C_NULL, C_NULL, C_NULL, 0, 0, 0)

_zlib_version() = unsafe_string(ccall((:zlibVersion, libz), Cstring, ()))

function _inflate_init!(s::ZStream, windowbits::Integer)
    ret = ccall(
        (:inflateInit2_, libz), Cint, (Ref{ZStream}, Cint, Cstring, Cint),
        s, Cint(windowbits), _zlib_version(), Cint(sizeof(ZStream)),
    )
    ret == Z_OK || error("inflateInit2_ failed (code $ret)")
    return s
end

_inflate!(s::ZStream, flush::Cint) = ccall((:inflate, libz), Cint, (Ref{ZStream}, Cint), s, flush)
_inflate_end!(s::ZStream) = ccall((:inflateEnd, libz), Cint, (Ref{ZStream},), s)

function _set_dictionary!(s::ZStream, dict::Vector{UInt8})
    ret = GC.@preserve dict ccall(
        (:inflateSetDictionary, libz), Cint, (Ref{ZStream}, Ptr{UInt8}, Cuint),
        s, pointer(dict), Cuint(length(dict)),
    )
    ret == Z_OK || error("inflateSetDictionary failed (code $ret)")
    return nothing
end

function _prime!(s::ZStream, bits::Integer, value::Integer)
    ret = ccall((:inflatePrime, libz), Cint, (Ref{ZStream}, Cint, Cint), s, Cint(bits), Cint(value))
    ret == Z_OK || error("inflatePrime failed (code $ret)")
    return nothing
end

# ── Checkpoint ──────────────────────────────────────────────────────────────────
"""
    Checkpoint

A resumable position in a gzip stream. `comp_off`/`unc_off` are the compressed and
uncompressed byte offsets at a DEFLATE block boundary. DEFLATE blocks are not
byte-aligned, so `bits` (0–7) carries the sub-byte remainder of the previous byte and
`prev_byte` is that byte; when `bits > 0` the decoder is seeded with
`inflatePrime(bits, prev_byte >> (8 - bits))`. `window` is the 32 KiB of uncompressed
data preceding `unc_off`, injected via `inflateSetDictionary`.
"""
struct Checkpoint
    comp_off::Int
    unc_off::Int
    bits::Int
    prev_byte::UInt8
    window::Vector{UInt8}
end

"""
    nearest_checkpoint(checkpoints, target) -> Checkpoint

The last checkpoint with `unc_off ≤ target` — the cheapest resume point for a member
starting at uncompressed offset `target`. `checkpoints` must be in stream order (`comp_off`
is monotonic in `unc_off`). Falls back to the first checkpoint when `target` precedes all
of them.
"""
function nearest_checkpoint(checkpoints::Vector{Checkpoint}, target::Integer)
    lo, hi, ans = 1, length(checkpoints), 1
    while lo <= hi
        mid = (lo + hi) ÷ 2
        if checkpoints[mid].unc_off <= target
            ans = mid
            lo = mid + 1
        else
            hi = mid - 1
        end
    end
    return checkpoints[ans]
end

# ── Random-access extractor (runtime) ────────────────────────────────────────────
"""
    ExtractState(ckpt; skip, nbytes)

Push-style random-access decoder seeded from `ckpt`. After construction, feed
compressed bytes (starting at `ckpt.comp_off`) with [`extract_feed!`](@ref); the first
`skip` decompressed bytes are discarded and the next `nbytes` are collected into
`.out`, which the caller may empty between two calls. Stop feeding once [`extract_done`](@ref) is
true.
"""
mutable struct ExtractState
    const s::ZStream
    skip_remaining::Int
    want::Int                 # bytes that are still to be collected
    const out::Vector{UInt8}
    const outbuf::Vector{UInt8}
    done::Bool
end

function ExtractState(ckpt::Checkpoint; skip::Integer, nbytes::Integer)
    # Raw DEFLATE resumed at the checkpoint: prime the sub-byte bit remainder (when the
    # boundary is mid-byte) and seed the 32 KiB dictionary. The stream-start checkpoint
    # sits at the first block (comp_off just past the gzip header) with bits 0 and an empty
    # window — no prime or dictionary, since the first block has no back-references.
    s = _inflate_init!(ZStream(), WBITS_RAW)
    ckpt.bits != 0 && _prime!(s, ckpt.bits, ckpt.prev_byte >> (8 - ckpt.bits))
    isempty(ckpt.window) || _set_dictionary!(s, ckpt.window)
    state = ExtractState(s, Int(skip), Int(nbytes), UInt8[], Vector{UInt8}(undef, 1 << 18), false)
    # Ending a stream twice does nothing.
    return finalizer(st -> _inflate_end!(st.s), state)
end

extract_done(st::ExtractState) = st.done

"""
    extract_feed!(st::ExtractState, bytes) -> Bool

Push compressed `bytes` into the extractor. Returns `true` once the requested payload
has been fully collected (or the stream ended).
"""
function extract_feed!(st::ExtractState, bytes::AbstractVector{UInt8})
    (st.done || isempty(bytes)) && return st.done
    buf = bytes isa Vector{UInt8} ? bytes : Vector{UInt8}(bytes)
    GC.@preserve buf begin
        st.s.next_in = pointer(buf)
        st.s.avail_in = Cuint(length(buf))
        # With a full output buffer, zlib may hold more output although it has read all input.
        while (st.s.avail_in > 0 || st.s.avail_out == 0) && !st.done
            GC.@preserve st begin
                st.s.next_out = pointer(st.outbuf)
                st.s.avail_out = Cuint(length(st.outbuf))
                ret = _inflate!(st.s, Z_NO_FLUSH)
                produced = length(st.outbuf) - Int(st.s.avail_out)
                off = 1
                if st.skip_remaining > 0 && produced > 0
                    drop = min(st.skip_remaining, produced)
                    st.skip_remaining -= drop
                    off += drop
                end
                if off <= produced && st.want > 0
                    take = min(produced - off + 1, st.want)
                    append!(st.out, view(st.outbuf, off:(off + take - 1)))
                    st.want -= take
                end
                st.want == 0 && (st.done = true)
                if ret == Z_STREAM_END
                    st.done = true
                    break
                end
                (ret == Z_OK || ret == Z_BUF_ERROR) ||
                    error("inflate failed during extract (code $ret)")
                ret == Z_BUF_ERROR && st.s.avail_out == length(st.outbuf) && break
            end
        end
    end
    st.done && _inflate_end!(st.s)
    return st.done
end

# ── Index file ──────────────────────────────────────────────────────
# Binary blob: magic, interval, count, then per checkpoint a fixed header and
# the raw 32 KiB window. Callers may gzip the whole blob when storing it on disk.
const _INDEX_MAGIC = b"ZRX1"

"""
    read_index(io) -> (interval::Int, checkpoints::Vector{Checkpoint})

Read an index written by `scripts/archive_scan.jl`. `checkpoints` are in stream order.
"""
function read_index(io::IO)
    magic = read(io, 4)
    magic == _INDEX_MAGIC || error("not a zran index (bad magic $(magic))")
    interval = Int(read(io, Int64))
    n = Int(read(io, Int64))
    cps = Vector{Checkpoint}(undef, n)
    for i in 1:n
        comp_off = Int(read(io, Int64))
        unc_off = Int(read(io, Int64))
        bits = Int(read(io, Int32))
        prev_byte = read(io, UInt8)
        wlen = Int(read(io, Int32))
        window = read(io, wlen)
        cps[i] = Checkpoint(comp_off, unc_off, bits, prev_byte, window)
    end
    return interval, cps
end

end # module Zran
