#!/usr/bin/env julia
#
# Maintainer tool — check, and where needed repair, the dictionary windows of a committed zran
# checkpoint index without streaming the archive again.
#
# A checkpoint must carry the 32 KiB of output that precede its block boundary `unc_off`. An
# index may instead hold the 32 KiB that precede some later offset `unc_off + d`, still in
# front of the member the checkpoint was made for. Resuming from such a checkpoint succeeds but
# resolves back-references to the wrong bytes.
#
# The correct window can be computed from the wrong one. DEFLATE decoding does not depend on
# the window contents, so decoding the `N = data_offset - unc_off` bytes in front of the member
# with three synthetic windows tells for every output byte whether it is a literal or a copy of
# a window byte, and of which one. The shift `d` is the one for which the stored window agrees
# with that symbolic output, and the agreement then yields the missing window bytes. Window
# bytes that stay undetermined are not referenced by the member. Each repaired checkpoint has
# to reproduce the stored window and a valid tar header for the member.
#
# Usage:
#   julia -t 8 --project=. scripts/repair_zran_index.jl [--write] [--report CSV] ARCHIVE ...
#
# ARCHIVE is a CMRxRecon-300 set (demo, training, validation, test) or a fastMRI `.tar.gz`
# archive key, for which a signed URL must be stored (`MRITestData.set_fastmri_urls!`).
#
#   --write       overwrite the index under data/ (default: only report)
#   --report CSV  list every member with the shift found (-1: window decoded from the checkpoint
#                 before) and the number of bytes the committed index extracted wrongly

using MRITestData
using MRITestData: TarIO, Zran

include(joinpath(@__DIR__, "archive_scan.jl"))
using .ArchiveScan: ArchiveScan
import CodecZlib

const WINDOW = Zran.WINDOW_SIZE

struct Member
    path::String
    data_offset::Int
    size::Int
end

# ── Decoding with a chosen window ─────────────────────────────────────────────

# The first `n` bytes of output after `ck`, decoded from `comp` with `window` as dictionary;
# fewer when `comp` is too short.
function decode(ck::Zran.Checkpoint, window::Vector{UInt8}, comp::Vector{UInt8}, n::Int)
    seeded = Zran.Checkpoint(ck.comp_off, ck.unc_off, ck.bits, ck.prev_byte, window)
    ex = Zran.ExtractState(seeded; skip = 0, nbytes = n)
    Zran.extract_feed!(ex, comp)
    Zran.extract_done(ex) || Zran._inflate_end!(ex.s)
    return ex.out
end

# `sym[k]` describes byte `k` of `[window; output]`: a value ≥ 0 is the byte itself, a value
# `-i` is a copy of window byte `i`.
function symbolic_output(ck::Zran.Checkpoint, wlen::Int, comp::Vector{UInt8}, n::Int)
    low = UInt8[(i - 1) & 0xff for i in 1:wlen]
    high = UInt8[(i - 1) >> 8 for i in 1:wlen]
    a, b, c = decode(ck, low, comp, n), decode(ck, high, comp, n), decode(ck, .~low, comp, n)
    length(a) == length(b) == length(c) == n || return nothing
    sym = Vector{Int32}(undef, wlen + n)
    for i in 1:wlen
        sym[i] = -i
    end
    for j in 1:n
        sym[wlen + j] = a[j] == c[j] ? Int32(a[j]) : -(Int32(a[j]) + (Int32(b[j]) << 8) + Int32(1))
    end
    return sym
end

# ── Solving for the shift and the window ──────────────────────────────────────

struct Solution
    shift::Int
    evidence::Int                       # bytes at which the hypothesis could have failed
    window::Vector{Union{Nothing, UInt8}}
end

# The window implied by `stored` ending `d` bytes after the boundary, or `nothing` when that
# contradicts the decoded output.
function solve_window(sym::Vector{Int32}, wlen::Int, stored::Vector{UInt8}, d::Int)
    start = d + wlen - length(stored)
    start >= 0 || return nothing
    window = Vector{Union{Nothing, UInt8}}(nothing, wlen)
    evidence = 0
    # From the end: output literals there refute most wrong shifts within a few bytes.
    for i in length(stored):-1:1
        s = sym[start + i]
        if s >= 0
            s == stored[i] || return nothing
            evidence += 1
        elseif window[-s] === nothing
            window[-s] = stored[i]
        else
            window[-s] == stored[i] || return nothing
            evidence += 1
        end
    end
    return Solution(d, evidence, window)
end

# Values of `sym[range]` under `window`; `nothing` where undetermined.
resolve(sym, window, range) = [sym[k] >= 0 ? UInt8(sym[k]) : window[-sym[k]] for k in range]

const MIN_EVIDENCE = 64

# Returns `(status, solution)` with status `:ok`, `:repaired`, `:ambiguous` or `:failed`.
function repair_checkpoint(ck::Zran.Checkpoint, m::Member, comp::Vector{UInt8})
    wlen = min(WINDOW, ck.unc_off)
    n = m.data_offset - ck.unc_off
    sym = symbolic_output(ck, wlen, comp, n)
    sym === nothing && return :failed, nothing

    function header_ok(s::Solution)
        h = resolve(sym, s.window, (wlen + n - 511):(wlen + n))
        return any(isnothing, h) || TarIO.header_matches(UInt8.(h), m.size)
    end
    found = Solution[]
    for d in 0:n
        s = solve_window(sym, wlen, ck.window, d)
        s === nothing || !header_ok(s) || push!(found, s)
    end
    isempty(found) && return :failed, nothing

    # Hypotheses are equivalent when they agree on the output in front of the member, which is
    # all that the member can refer to.
    tail(s) = resolve(sym, s.window, max(1, wlen + n - WINDOW + 1):(wlen + n))
    strong = filter(s -> s.shift > 0 && s.evidence >= MIN_EVIDENCE, found)
    candidates = isempty(strong) ? found : strong
    allequal(tail(s) for s in candidates) || return :ambiguous, nothing
    best = argmax(s -> s.evidence, candidates)
    return (best.shift == 0 ? :ok : :repaired), best
end

repaired_checkpoint(ck, s::Solution) =
    Zran.Checkpoint(ck.comp_off, ck.unc_off, ck.bits, ck.prev_byte, UInt8[something(b, 0x00) for b in s.window])

# ── Driver ────────────────────────────────────────────────────────────────────

const FETCH_BYTES = 1 << 20

# Output of `f(comp)`, where `comp` is fetched from `pos` on in growing amounts until `f`
# returns something other than `nothing`. `f` also receives whether `comp` can still grow.
function with_compressed(f, read_at, pos::Int)
    len = FETCH_BYTES
    comp = read_at(pos, len)
    while true
        more = length(comp) == len
        r = f(comp, more)
        r === nothing || return r
        append!(comp, read_at(pos + len, 3 * len))
        len *= 4
    end
    return
end

# Number of bytes of `m` that `old` decodes differently from `new`. Two decodes that agree on
# 32 KiB in a row agree from there on.
function corrupted_bytes(read_at, old::Zran.Checkpoint, new::Zran.Checkpoint, m::Member)
    skip = m.data_offset - old.unc_off
    return with_compressed(read_at, old.comp_off) do comp, more
        total = skip + m.size
        a, b = decode(old, old.window, comp, total), decode(new, new.window, comp, total)
        from = (skip + 1):length(a)
        last_bad = findlast(k -> a[k] != b[k], eachindex(a))
        settled = length(a) == total || length(a) - something(last_bad, 0) >= WINDOW
        (settled && length(a) >= skip + 1) || !more || return nothing
        return count(k -> a[k] != b[k], from)
    end
end

function process(cps::Vector{Zran.Checkpoint}, members::Vector{Member}, read_at)
    members = sort(members; by = m -> m.data_offset)
    offsets = [m.data_offset for m in members]
    last_of = [searchsortedlast(offsets, k < length(cps) ? cps[k + 1].unc_off - 1 : typemax(Int)) for k in eachindex(cps)]
    results = asyncmap(eachindex(cps); ntasks = 8) do k
        ck = cps[k]
        own = members[searchsortedfirst(offsets, ck.unc_off + 1):last_of[k]]
        ck.unc_off == 0 && return (ck, [(m, :ok, 0, 0) for m in own])
        isempty(own) && error("no member after checkpoint $k")
        m = first(own)
        status, s = with_compressed(read_at, ck.comp_off) do comp, more
            r = fetch(Threads.@spawn repair_checkpoint(ck, m, comp))
            (r[1] === :failed && more && length(comp) < 2^24) ? nothing : r
        end
        status === :ok && return (ck, [(m, :ok, 0, 0) for m in own])
        status === :repaired || return (ck, [(m, status, -1, -1) for m in own])
        new = repaired_checkpoint(ck, s)
        # The repaired window has to lead to the window that was stored.
        check = with_compressed(read_at, ck.comp_off) do comp, more
            out = decode(new, new.window, comp, s.shift)
            length(out) == s.shift || !more ? out : nothing
        end
        last([new.window; check], length(ck.window)) == ck.window ||
            return (ck, [(m, :failed, -1, -1) for m in own])
        return (new, [(m, :repaired, s.shift, corrupted_bytes(read_at, ck, new, m)) for m in own])
    end
    fixed, rows = collect(first.(results)), collect(last.(results))
    # Where the stored window leaves more than one solution, take the window from the output
    # that the checkpoint before leads to.
    for k in eachindex(cps)
        any(r -> r[2] in (:ambiguous, :failed), rows[k]) || continue
        ck = cps[k]
        k > 1 && fixed[k - 1].unc_off <= ck.unc_off - WINDOW || continue
        window = decode_window(fixed[k - 1], ck, read_at)
        new = Zran.Checkpoint(ck.comp_off, ck.unc_off, ck.bits, ck.prev_byte, window)
        fixed[k] = new
        status = window == ck.window ? :ok : :repaired
        rows[k] = [(m, status, -1, corrupted_bytes(read_at, ck, new, m)) for (m, _, _, _) in rows[k]]
    end
    return fixed, reduce(vcat, rows)
end

# The window of `ck`, decoded from the earlier checkpoint `from`.
function decode_window(from::Zran.Checkpoint, ck::Zran.Checkpoint, read_at)
    wlen = min(WINDOW, ck.unc_off)
    ex = Zran.ExtractState(from; skip = ck.unc_off - wlen - from.unc_off, nbytes = wlen)
    pos = from.comp_off
    while !Zran.extract_done(ex)
        comp = read_at(pos, 16 * FETCH_BYTES)
        isempty(comp) && error("the archive ends in front of the checkpoint")
        Zran.extract_feed!(ex, comp)
        pos += length(comp)
    end
    return ex.out
end

function read_checkpoints(path)
    blob = CodecZlib.transcode(CodecZlib.GzipDecompressor, read(path))
    return Zran.read_index(IOBuffer(blob))
end

function write_checkpoints(path, interval, cps)
    blob = IOBuffer()
    ArchiveScan.write_index(blob, interval, cps)
    write(path, CodecZlib.transcode(CodecZlib.GzipCompressor, take!(blob)))
    return path
end

# `(index path, members, read_at)` of an archive, where `read_at(pos, len)` returns up to
# `len` compressed bytes.
function open_archive(name::AbstractString)
    data = normpath(joinpath(@__DIR__, "..", "data"))
    if name in ("demo", "training", "validation", "test")
        rows = split.(readlines(joinpath(data, "cmrxrecon300_$(name)_map.csv"))[2:end], ',')
        members = [Member(r[1], parse(Int, r[6]), parse(Int, r[7])) for r in rows]
        ordered, chunk = MRITestData._load_parts300!(name)
        token = MRITestData.get_synapse_token()
        urls = Dict{Int, String}()
        lk = ReentrantLock()
        presign_with_retry = retry(
            MRITestData._synapse_presigned_url;
            delays = ExponentialBackOff(; n = 8, first_delay = 2, max_delay = 60),
        )
        # Synapse limits the request rate (HTTP 429), so concurrent readers share one URL per
        # fragment. `stale` is the URL that failed.
        presign!(frag, stale) = lock(lk) do
            url = get(urls, frag, nothing)
            url === nothing || url == stale || return url
            return urls[frag] = presign_with_retry(ordered[frag + 1], token)
        end
        function read_at(pos, len)
            out = UInt8[]
            while length(out) < len
                frag, within = divrem(pos + length(out), chunk)
                frag < length(ordered) || break
                url = presign!(frag, nothing)
                stop = min(within + len - length(out), chunk) - 1
                part = MRITestData._download_range_retrying(url, () -> presign!(frag, url), within, stop)
                append!(out, part)
                length(part) == stop - within + 1 || break
            end
            return out
        end
        return joinpath(data, "cmrxrecon300_$(name)_index.bin.gz"), members, read_at
    end
    rows = split.(readlines(joinpath(data, "fastmri_map.csv"))[2:end], ',')
    members = [Member(r[1], parse(Int, r[3]), parse(Int, r[4])) for r in rows if r[2] == name]
    isempty(members) && error("unknown archive $(repr(name))")
    url = MRITestData.get_fastmri_url(name)
    read_fastmri(pos, len) = MRITestData._download_range(url, pos, pos + len - 1)
    return MRITestData._fastmri_gz_index_path(name), members, read_fastmri
end

function main(args)
    write_index, report, names = false, nothing, String[]
    i = 1
    while i <= length(args)
        if args[i] == "--write"
            write_index = true
        elseif args[i] == "--report" && i < length(args)
            report = args[i += 1]
        else
            push!(names, args[i])
        end
        i += 1
    end
    isempty(names) && error("usage: julia repair_zran_index.jl [--write] [--report CSV] ARCHIVE ...")
    lines = ["archive,path,status,window_shift,corrupted_bytes"]
    for name in names
        path, members, read_at = open_archive(name)
        interval, cps = read_checkpoints(path)
        fixed, rows = process(cps, members, read_at)
        for (m, status, shift, bad) in rows
            push!(lines, join((name, m.path, status, shift, bad), ','))
        end
        n(f) = count(f, rows)
        @info "checked $name" members = length(rows) ok = n(r -> r[2] === :ok) repaired = n(r -> r[2] === :repaired) corrupted = n(r -> r[4] > 0) unresolved = n(r -> r[2] in (:ambiguous, :failed))
        write_index && any(r -> r[2] === :repaired, rows) && write_checkpoints(path, interval, fixed)
    end
    report === nothing || write(report, join(lines, '\n') * "\n")
    return nothing
end

abspath(PROGRAM_FILE) == abspath(@__FILE__) && main(ARGS)
