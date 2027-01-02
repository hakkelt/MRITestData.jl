# Byte ranges of a remote file or archive.

# Requests that run at the same time when a long range is copied.
const _PARALLEL_REQUESTS = 4
# Bytes per request.
const _BLOCK_BYTES = 8 * 1024^2

# ── One HTTP request ─────────────────────────────────────────────────────────────

# Whether the server of `url` answers byte ranges, and the size of the file (0 when unknown).
function _probe_url(url::AbstractString; timeout::Real = 15)::Tuple{Bool, Int}
    try
        resp = Downloads.request(String(url); method = "HEAD", output = devnull, timeout = float(timeout))
        200 <= resp.status < 300 || return false, 0
        accept_ranges = false
        content_length = 0
        for (k, v) in resp.headers
            lk = lowercase(k)
            if lk == "accept-ranges"
                accept_ranges = lowercase(strip(v)) == "bytes"
            elseif lk == "content-length"
                n = tryparse(Int, strip(v))
                n === nothing || (content_length = n)
            end
        end
        return accept_ranges, content_length
    catch err
        err isa Downloads.RequestError || rethrow()
        return false, 0
    end
end

# The bytes `first_byte` to `last_byte` of `url`, fewer if the file ends before.
function _download_range(url::AbstractString, first_byte::Int, last_byte::Int)::Vector{UInt8}
    buf = IOBuffer()
    response = _get(url, buf, "Range" => "bytes=$first_byte-$last_byte")
    bytes = take!(buf)
    _check_range_response(response, length(bytes), first_byte, last_byte)
    return bytes
end

# `GET` request that throws unless the server reports success.
function _get(url::AbstractString, output, header::Pair{String, String})
    response = Downloads.request(String(url); output, headers = [header])::Downloads.Response
    200 <= response.status < 300 || throw(Downloads.RequestError(response.url, 0, "", response))
    return response
end

# `(first, last, total)` of a `Content-Range` header, with `total = nothing` when the server does
# not state it.
function _content_range(response::Downloads.Response)
    i = findfirst(h -> lowercase(first(h)) == "content-range", response.headers)
    m = i === nothing ? nothing : match(r"^bytes (\d+)-(\d+)/(\d+|\*)$", strip(last(response.headers[i])))
    m === nothing && error("the server sent a partial response without a valid Content-Range")
    return parse(Int, something(m[1])), parse(Int, something(m[2])), tryparse(Int, something(m[3]))
end

# Throw unless `response` carries the requested bytes. A server that ignores the `Range`
# header answers 200 with the whole file. Only the end of the file may cut a range short.
function _check_range_response(response::Downloads.Response, nbytes::Int, start_byte::Int, end_byte::Int)
    response.status == 206 || error("the server ignored the byte range of the request (status $(response.status))")
    first_byte, last_byte, total = _content_range(response)
    complete = last_byte == end_byte || (total !== nothing && last_byte == total - 1 < end_byte)
    first_byte == start_byte && complete && nbytes == last_byte - first_byte + 1 ||
        error("requested bytes $start_byte-$end_byte, received $nbytes bytes of range $first_byte-$last_byte")
    return nothing
end

# ── From an address to a URL ─────────────────────────────────────────────────────

const _DATA_DIR = normpath(joinpath(@__DIR__, "..", "..", "data"))
const _SYNAPSE_REPO = "https://repo-prod.prod.sagebase.org/repo/v1"

const _ARCHIVE_PARTS = Dict{String, Tuple{Vector{String}, Int}}()

# Synapse entity ids of the parts of an archive, in order, and the size of a part in bytes.
function _archive_parts(archive::AbstractString)
    return lock(_SESSION_LOCK) do
        get!(_ARCHIVE_PARTS, archive) do
            table = TOML.parsefile(joinpath(_DATA_DIR, "$(archive)_parts.toml"))
            number(name) = (m = match(r"(\d+)$", name); m === nothing ? 0 : parse(Int, something(m[1])))
            parts = sort!(collect(table["parts"]); by = p -> number(first(p)))
            return String[last(p) for p in parts], Int(table["chunk_size"])
        end
    end
end

# The URL that serves byte ranges of `address`. One returned for `REDIRECTING_URL` or
# `SYNAPSE_PARTS` expires.
function _resolve_url(access::Access, address::AbstractString)::String
    if access === PUBLIC_URL
        return address
    elseif access === SIGNED_URL
        return _fastmri_url(address)
    elseif access === REDIRECTING_URL
        return _get(address, devnull, "Range" => "bytes=0-0").url
    end
    token = _synapse_token()
    isempty(token) && error(
        "no Synapse token set; call MRITestData.set_synapse_token!(token) or set " *
            "ENV[\"SYNAPSE_AUTH_TOKEN\"]. It needs a free Synapse account, and CMRxRecon2024 also the " *
            "registration for the challenge (see the README).",
    )
    io = IOBuffer()
    # With `redirect=false` the body of the response is the URL, so the token is not sent to the
    # storage server.
    _get("$(_SYNAPSE_REPO)/entity/$(address)/file?redirect=false", io, "Authorization" => "Bearer $(token)")
    return strip(String(take!(io)))
end

# ── Ranges of an archive ─────────────────────────────────────────────────────────

"""
    ArchiveReader(location)

Reads byte ranges of the file or archive at `location`, see [`_read_range`](@ref). A URL is
resolved on first use and kept until the server rejects it.
"""
struct ArchiveReader
    access::Access
    parts::Vector{String}     # addresses, in the order of their content
    part_size::Int
    urls::Vector{String}      # resolved URL of every part, "" when there is none
    lock::ReentrantLock
end

ArchiveReader(access::Access, parts::Vector{String}, part_size::Int) =
    ArchiveReader(access, parts, part_size, fill("", length(parts)), ReentrantLock())

function ArchiveReader(location::FileLocation)
    location.access === SYNAPSE_PARTS &&
        return ArchiveReader(SYNAPSE_PARTS, _archive_parts(location.address)...)
    return ArchiveReader(location.access, [location.address], typemax(Int))
end

# Requests that run at the same time share one URL: mridata.org counts every redirect as a
# download, and Synapse limits how many links it hands out.
function _part_url!(r::ArchiveReader, part::Int, resolve = _resolve_url)
    return lock(r.lock) do
        isempty(r.urls[part]) && (r.urls[part] = resolve(r.access, r.parts[part]))
        return r.urls[part]
    end
end

# Forget `url`, unless another request has replaced it.
_drop_url!(r::ArchiveReader, part::Int, url::AbstractString) =
    lock(() -> r.urls[part] == url && (r.urls[part] = ""), r.lock)

# Codes of libcurl for a connection that was not made, broke off or came to a halt:
# CURLE_COULDNT_CONNECT, CURLE_HTTP2, CURLE_PARTIAL_FILE, CURLE_OPERATION_TIMEDOUT,
# CURLE_SSL_CONNECT_ERROR, CURLE_GOT_NOTHING, CURLE_SEND_ERROR, CURLE_RECV_ERROR and
# CURLE_HTTP2_STREAM.
const _BROKEN_TRANSFER = (7, 16, 18, 28, 35, 52, 55, 56, 92)

# What to do about a failed request: `:wait` and repeat it, repeat it with a `:new_url`, or
# `:fail`.
function _reaction(access::Access, err::Downloads.RequestError)
    err.code in _BROKEN_TRANSFER && return :wait
    status = err.response.status
    (status == 429 || 500 <= status <= 599) && return :wait
    access === REDIRECTING_URL && status in (403, 410) && return :new_url
    # The storage of Synapse answers a fraction of valid requests with 403.
    access === SYNAPSE_PARTS && status == 403 && return :wait
    return :fail
end

const _ATTEMPTS = 8
const _FIRST_WAIT_SECONDS = 0.5
# How often one request may ask a redirecting address for a new URL. mridata.org counts each time as
# a download.
const _NEW_URLS = 2

# `err` without the query of its URLs, which holds the signature of a private link.
function _without_signature(err::Downloads.RequestError)
    strip_query(url) = String(first(split(url, '?')))
    r = err.response
    response = Downloads.Response(r.proto, strip_query(r.url), r.status, r.message, r.headers)
    return Downloads.RequestError(strip_query(err.url), err.code, err.message, response)
end

# Bytes `first_byte` to `last_byte` of one part. The wait doubles with every failure. On Synapse
# every second failure also drops the URL, since an expired one cannot be told from other failures.
# `fetch`, `resolve` and `pause` are replaced in tests.
function _read_part(
        r::ArchiveReader, part::Int, first_byte::Int, last_byte::Int;
        fetch = _download_range, resolve = _resolve_url, pause = sleep,
    )::Vector{UInt8}
    waits = new_urls = 0
    for attempt in 1:_ATTEMPTS
        url = ""
        failure = try
            url = _part_url!(r, part, resolve)
            return fetch(url, first_byte, last_byte)
        catch err
            err isa Downloads.RequestError ? err : rethrow()
        end
        # Thrown outside of the `catch` block: an error shows the ones that it was caused by.
        r.access === SIGNED_URL && failure.response.status == 403 && error(
            "the server rejected the download link of $(r.parts[part]). The links of fastMRI " *
                "expire; request new ones at https://fastmri.med.nyu.edu and register them " *
                "with `MRITestData.set_fastmri_urls!`.",
        )
        reaction = _reaction(r.access, failure)
        (reaction === :fail || attempt == _ATTEMPTS || new_urls == _NEW_URLS) && throw(_without_signature(failure))
        if reaction === :wait
            pause(_FIRST_WAIT_SECONDS * 2.0^waits)
            waits += 1
            r.access === SYNAPSE_PARTS && iseven(waits) && _drop_url!(r, part, url)
        else
            new_urls += 1
            _drop_url!(r, part, url)
        end
    end
    return error("unreachable")
end

"""
    _read_range(reader, first_byte, last_byte) -> Vector{UInt8}

The bytes `first_byte` to `last_byte` of an archive, counted from 0 and both included. Fewer are
returned when the archive ends before.
"""
function _read_range(r::ArchiveReader, first_byte::Int, last_byte::Int; kwargs...)::Vector{UInt8}
    out = UInt8[]
    while first_byte <= last_byte
        before, within = divrem(first_byte, r.part_size)
        before < length(r.parts) || break
        n = min(last_byte - first_byte + 1, r.part_size - within)
        bytes = _read_part(r, before + 1, within, within + n - 1; kwargs...)
        out = isempty(out) ? bytes : append!(out, bytes)
        length(bytes) == n || break
        first_byte += n
    end
    return out
end

# The last `n` bytes of an archive that is stored in one part, and its size. A `HEAD` request
# would not do for the size, because a signed link is valid for `GET` only.
function _read_tail(r::ArchiveReader, n::Int)
    total = Ref(0)
    bytes = _read_part(
        r, 1, 0, n - 1;
        fetch = function (url, _, _)
            buf = IOBuffer()
            _, last_byte, size = _content_range(_get(url, buf, "Range" => "bytes=-$n"))
            total[] = something(size, last_byte + 1)
            return take!(buf)
        end,
    )
    return bytes, total[]
end
