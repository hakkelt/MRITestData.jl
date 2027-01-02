@testitem "transport: failed requests (offline)" begin
    using MRITestData: ArchiveReader, PUBLIC_URL, REDIRECTING_URL, SIGNED_URL, SYNAPSE_PARTS, _read_part, Downloads

    http_error(status, code = 0) = Downloads.RequestError(
        "https://example.invalid/x", code, "HTTP/1.1 $status",
        Downloads.Response("https", "https://example.invalid/x", status, "HTTP/1.1 $status", Pair{String, String}[]),
    )

    # Read 5 bytes from a server whose first `nfail` answers are `status` (or an error). Returns the bytes or
    # the error, the URL of every request, and the waits between them. Every resolved URL has a
    # number of its own.
    function run(access, nfail, status)
        urls, waits, resolved = String[], Float64[], Ref(0)
        reader = ArchiveReader(access, ["archive"], typemax(Int))
        fetch = function (url, first_byte, last_byte)
            push!(urls, url)
            length(urls) <= nfail && throw(status isa Int ? http_error(status) : status)
            return UInt8.(first_byte:last_byte)
        end
        resolve = (_, address) -> "$address$(resolved[] += 1)"
        result = try
            _read_part(reader, 1, 3, 7; fetch, resolve, pause = t -> push!(waits, t))
        catch err
            err
        end
        return result, urls, waits
    end

    @test run(PUBLIC_URL, 0, 0) == (3:7, ["archive1"], [])

    # Server errors are repeated for every kind of address.
    for access in instances(MRITestData.Access), status in (429, 503)
        @test run(access, 1, status) == (3:7, ["archive1", "archive1"], [0.5])
    end

    # A transfer that came to a halt is repeated, an unknown host is not.
    @test run(PUBLIC_URL, 1, http_error(0, 28)) == (3:7, ["archive1", "archive1"], [0.5])
    @test run(PUBLIC_URL, 1, http_error(0, 6))[1] isa Downloads.RequestError

    # Synapse answers valid requests with 403 now and then, and an expired link too.
    @test run(SYNAPSE_PARTS, 2, 403) == (3:7, ["archive1", "archive1", "archive2"], [0.5, 1.0])
    result, urls, waits = run(SYNAPSE_PARTS, typemax(Int), 403)
    @test result isa Downloads.RequestError && result.response.status == 403
    @test length(urls) == 8 && length(waits) == 7

    # A link that a redirect led to has expired: ask for a new one at once.
    @test run(REDIRECTING_URL, 1, 403) == (3:7, ["archive1", "archive2"], [])
    @test run(REDIRECTING_URL, 1, 410) == (3:7, ["archive1", "archive2"], [])

    # mridata.org counts every request for a new link, so there are few of them.
    result, urls, waits = run(REDIRECTING_URL, typemax(Int), 403)
    @test result isa Downloads.RequestError && length(urls) == 3
    @test run(REDIRECTING_URL, 3, 503)[2] == fill("archive1", 4)
    # A connection that was refused or broke off is repeated.
    @test run(PUBLIC_URL, 1, http_error(0, 7))[1] == 3:7

    # Errors do not show the signature of a link.
    private = Downloads.RequestError(
        "https://x/file?Signature=secret", 0, "",
        Downloads.Response("https", "https://x/file?Signature=secret", 404, "", Pair{String, String}[]),
    )
    result, _, _ = run(SIGNED_URL, typemax(Int), private)
    @test result isa Downloads.RequestError && result.url == "https://x/file"
    @test !occursin("secret", sprint(dump, result))

    # Repeating these requests cannot help.
    for (access, status) in ((PUBLIC_URL, 403), (PUBLIC_URL, 404), (SYNAPSE_PARTS, 404), (SIGNED_URL, 404))
        result, urls, waits = run(access, typemax(Int), status)
        @test result isa Downloads.RequestError
        @test length(urls) == 1 && isempty(waits)
    end
    result, urls, _ = run(SIGNED_URL, typemax(Int), 403)
    @test occursin("set_fastmri_urls!", sprint(showerror, result))
    @test length(urls) == 1
end

@testitem "transport: a ZIP member that compresses well (offline)" begin
    using MRITestData: FileLocation, ZIP_MEMBER, CodecZlib, _extract

    # Near multiples of the output buffer, zlib can have read all input before all output is taken.
    for n in (4 * 2^18 + 28, 4 * 2^18 + 65, 4 * 2^18 + 102, 4 * 2^18 + 176)
        stored = transcode(CodecZlib.DeflateCompressor, zeros(UInt8, n))
        location = FileLocation("x"; packing = ZIP_MEMBER, deflated = true, stored_bytes = length(stored), size = n)
        io = IOBuffer()
        _extract(io, location, (a, b) -> stored[(a + 1):min(b + 1, end)], nothing)
        @test take!(io) == zeros(UInt8, n)
    end
end

@testitem "transport: byte range responses are checked (offline)" begin
    using MRITestData: _check_range_response, Downloads

    response(status, headers = Pair{String, String}[]) =
        Downloads.Response("https", "https://example.com", status, "", headers)
    partial(range) = response(206, ["content-range" => range])

    @test _check_range_response(partial("bytes 10-19/100"), 10, 10, 19) === nothing
    @test _check_range_response(partial("bytes 10-19/*"), 10, 10, 19) === nothing
    @test _check_range_response(partial("bytes 90-99/100"), 10, 90, 120) === nothing   # end of file
    @test_throws "ignored the byte range" _check_range_response(response(200), 100, 10, 19)
    @test_throws "Content-Range" _check_range_response(response(206), 10, 10, 19)
    @test_throws "requested bytes 10-19" _check_range_response(partial("bytes 10-19/100"), 7, 10, 19)
    @test_throws "requested bytes 10-19" _check_range_response(partial("bytes 10-15/100"), 6, 10, 19)
    @test_throws "requested bytes 10-19" _check_range_response(partial("bytes 0-9/100"), 10, 10, 19)
end

@testitem "transport: ranges across archive parts (offline)" begin
    using MRITestData: ArchiveReader, SYNAPSE_PARTS, _archive_parts, _read_range

    archive = UInt8.(0:24)     # in parts of 10 bytes, the last one with 5
    requests = Tuple{String, Int, Int}[]
    fetch = function (url, first_byte, last_byte)
        push!(requests, (url, first_byte, last_byte))
        part = archive[(10 * parse(Int, url) + 1):min(10 * parse(Int, url) + 10, end)]
        return part[(first_byte + 1):min(last_byte + 1, end)]
    end
    read_bytes(first_byte, last_byte) = (
        empty!(requests);
        _read_range(ArchiveReader(SYNAPSE_PARTS, ["0", "1", "2"], 10), first_byte, last_byte; fetch, resolve = (_, part) -> part)
    )
    @test read_bytes(2, 5) == 2:5
    @test requests == [("0", 2, 5)]
    @test read_bytes(8, 21) == 8:21
    @test requests == [("0", 8, 9), ("1", 0, 9), ("2", 0, 1)]
    @test read_bytes(10, 19) == 10:19
    @test requests == [("1", 0, 9)]
    @test read_bytes(22, 40) == 22:24          # the archive ends before

    for (archive, n) in (
            "cmrxrecon2024" => 210, "cmrxrecon2024_aftercompetition" => 92, "cmrxrecon300_demo" => 1,
            "cmrxrecon300_training" => 17, "cmrxrecon300_validation" => 8, "cmrxrecon300_test" => 13,
        )
        parts, part_size = _archive_parts(archive)
        @test length(parts) == n && allunique(parts) && all(startswith("syn"), parts)
        @test part_size == (startswith(archive, "cmrxrecon2024") ? 4 : 16) * 1024^3
    end
end

@testitem "transport: members of ZIP and .tar.xz archives (offline)" begin
    using MRITestData
    using MRITestData: FileLocation, TARXZ_MEMBER, ZIP_MEMBER, _copy_range, _extract
    import CodecZlib

    read_from(archive) = (first_byte, last_byte) -> archive[(first_byte + 1):min(last_byte + 1, end)]
    function extract(archive, location)
        io, done = IOBuffer(), Int[]
        tail(n) = (archive[(end - n + 1):end], length(archive))
        _extract(io, location, read_from(archive), tail; update = n -> push!(done, n))
        @test issorted(done) && last(done) == location.size
        return take!(io)
    end

    # Larger than one request.
    data = repeat(rand(UInt8, 1_000), 10_000)
    for deflated in (false, true)
        stored = deflated ? transcode(CodecZlib.DeflateCompressor, data) : data
        archive = [rand(UInt8, 77); stored; rand(UInt8, 99)]
        location(size) = FileLocation(
            "a.zip"; packing = ZIP_MEMBER, offset = 77, stored_bytes = length(stored), deflated, size,
        )
        @test extract(archive, location(length(data))) == data
        @test_throws "bytes" extract(archive[1:(end - 200)], location(length(data)))
    end

    # `tar` archive with the output of `seq 1 150` and `seq 200 900`, in blocks of 1024 bytes.
    archive = hex2bytes(
        filter(
            !isspace, """
            fd377a585a000004e6d6b446020021011c00000010cf58cce003ff00f05d00308b8a87c40ef297a4f87540bab96cafd6
            6da5ac8f36af56a88804ad69e448fc4a2fe82f68f4259793f08cf1e252b75d2ddc16dafce8abab3480d308f8f3ea6f73
            e32fe898f18ce9214f2fdf6d8eb1086d0f6b8a5351f2b26fa9b843c81c851d3816b143d51f69d12ebeb69b1629ebe189
            d6c486804eba1c892ab3627e9b09210af65eacd27473b7a89cf7d95f50b4054ccd463b4d80a00524ce3c6a3699113097
            530d9907f1e28e02404113fea3c11461328bcb04db1d9604f8c490e257826f3d6f89d4a11668be7db3cbe2518a3f7027
            b8f9ffd7fbc75b7e0f718f20eed4090011ffce4c00dcae198f1145699de64000425cfdacf1ad61c5020021011c000000
            10cf58cce003ff00b15d00310b8a87c40ef297a4f87540bab96cafd9d289ec83e9209a20d4d13fa1ddf863d657654ccb
            7093147f3828476fda3fd96a5b67f824c112538b151fbd57328877a4d2f380569fd2b3ff7223c5a8b5c82046123617da
            644ceb3042e52e6279148560a6ea043a4307d5b34fe7af1a7b1c57695499898557a59d0c67c83b5efc912cde54dc133d
            72d5f3b6c26f0a3e166b6f582ae10e275a3444d3a78d0b19ccc5a6b32e1466eabc9e334943829718099a950000000000
            4c53a29beac0a080020021011c00000010cf58cce003ff00835d00198c836a471164612f81a904be69eab4fa19e67407
            8559731cb6eb2333eb4523d35dffc025ff8f5a3525c29e29975edca9ef17af562d534c84047b09cacc067ba308caea4a
            06ac2fc4085a6107399ad78258a2202f1f09db653c79eb03213c452a199c23a364ae11ef98de6d16309ef83f075235c8
            a86418ff9149069c4337c6e55d0f0000fcb88f9e12b2f27f020021011c00000010cf58cce003ff00bd5d001a8e02cbee
            d2a43bf7aca7d711488c023d91a2e036c3b67d3acb99e297b70f62f29973ee69c9220d4e5fbbc85c6c769576726c7772
            ce060053826338652648d83ee762570c99c71f47dc8e82aec8db13935c8eb75a90953996f5c73777476d3063b563b9cb
            857cef6080993147c0f3348f560eee0e04577fcfaa02f6c9d3b0281e1843582d1c113de03e7807cbc406e874927dd211
            f8e0f4bb383ca8cc9d8f804fb534e2988aab51ca598a00a046bbf4125d79094de659cdb09c76d0000000000087673006
            1584e148020021011c00000010cf58cce003ff005e5d001c0d023fb8e5cbabe4d74fc7f237fc950fd323e3aa61d18502
            6b248b46cfdb996ce12b42520ff7ebf1f5cebe7c3702aaba930f78f5254a9d59cf26418a2fd5591faef5985587a68735
            a03bd8f58deef0ef9b9c14117ac4dca2abdb911900000000f7b4e300b6a4f1cb020021011c00000010cf58cce003ff00
            0b5d00006ffdffffa3b77f46320000000c276920976378c3020021011c00000010cf58cce003ff000b5d00006ffdffff
            a3b77f46320000000c276920976378c3020021011c00000010cf58cce003ff000b5d00006ffdffffa3b77f4632000000
            0c276920976378c3020021011c00000010cf58cce003ff000b5d00006ffdffffa3b77f46320000000c276920976378c3
            020021011c00000010cf58cce003ff000b5d00006ffdffffa3b77f46320000000c276920976378c3000a8c028008cd01
            80089f018008d90180087a8008278008278008278008278008278008dd1157fa7234a091090000000004595a
            """
        ),
    )
    member(offset, size) = FileLocation(
        "a.tar.xz"; packing = TARXZ_MEMBER, offset, stored_bytes = size, size,
    )
    lines(range) = Vector{UInt8}(join(range, '\n') * "\n")
    a, b = lines(1:150), lines(200:900)
    @test extract(archive, member(512, length(a))) == a
    @test extract(archive, member(512 + 512 + 512, length(b))) == b
    @test_throws "index may be stale" extract(archive, member(10_000, 1_000))
    delete!(MRITestData._XZ_BLOCKS, "a.tar.xz")

    # A failed request ends the copy.
    @test_throws "no such block" _copy_range(IOBuffer(), (_, _) -> error("no such block"), 0, 10^8)
end
