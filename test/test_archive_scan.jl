@testitem "CMRxRecon-300 zran random access (offline)" begin
    using MRITestData
    using MRITestData: Zran
    import CodecZlib
    include(joinpath(pkgdir(MRITestData), "scripts", "archive_scan.jl"))

    # Moderately compressible, multi-block data so the scan captures several checkpoints
    # with non-trivial back-references (so the 32 KiB dictionary actually matters).
    data = rand(0x00:0x3f, 4_000_000)
    gz = CodecZlib.transcode(CodecZlib.GzipCompressor, data)

    collected = UInt8[]
    st = ArchiveScan.ScanState()
    # Capture a checkpoint at the start of every chunk (every block boundary), mimicking
    # the indexer's per-file `scan_capture!` calls; the first lands at the stream start.
    st.on_output = (buf, n) -> (ArchiveScan.scan_capture!(st); append!(collected, view(buf, 1:n)))
    # feed in irregular chunks to exercise the cross-chunk prev_byte bookkeeping
    let i = 1
        while i <= length(gz)
            j = min(i + 137_000, length(gz))
            ArchiveScan.scan_feed!(st, view(gz, i:j))
            i = j + 1
        end
    end
    cps = ArchiveScan.scan_finish!(st)

    @testset "scan decodes the whole stream and captures checkpoints" begin
        @test collected == data
        @test length(cps) >= 3
        # checkpoints advance monotonically in both axes; the first is the stream start
        @test issorted([c.comp_off for c in cps])
        @test issorted([c.unc_off for c in cps])
        @test cps[1].unc_off == 0 && isempty(cps[1].window)
    end

    @testset "extract from the stream-start checkpoint (first block, no dictionary)" begin
        ex = Zran.ExtractState(cps[1]; skip = 0, nbytes = 40_000)
        Zran.extract_feed!(ex, gz[(cps[1].comp_off + 1):end])
        @test ex.out == data[1:40_000]
    end

    @testset "random-access extract from a mid-stream checkpoint matches" begin
        target_off, target_len = 2_000_000, 77_777
        ck = cps[findlast(c -> c.unc_off <= target_off, cps)]
        ex = Zran.ExtractState(ck; skip = target_off - ck.unc_off, nbytes = target_len)
        let p = ck.comp_off + 1
            while !Zran.extract_done(ex) && p <= length(gz)
                q = min(p + 200_000, length(gz))
                Zran.extract_feed!(ex, view(gz, p:q))
                p = q + 1
            end
        end
        @test ex.out == data[(target_off + 1):(target_off + target_len)]
    end

    @testset "negative control: extracting without the dictionary is wrong" begin
        # Use a checkpoint with a non-empty window but bypass inflateSetDictionary by
        # zeroing it; the back-references then resolve against garbage.
        ck = cps[2]
        bad = Zran.Checkpoint(ck.comp_off, ck.unc_off, ck.bits, ck.prev_byte, zeros(UInt8, length(ck.window)))
        ex = Zran.ExtractState(bad; skip = 0, nbytes = 50_000)
        let p = ck.comp_off + 1
            while !Zran.extract_done(ex) && p <= length(gz)
                q = min(p + 200_000, length(gz))
                Zran.extract_feed!(ex, view(gz, p:q))
                p = q + 1
            end
        end
        @test ex.out != data[(ck.unc_off + 1):(ck.unc_off + 50_000)]
    end

    @testset "index (de)serialise round-trips through gzip" begin
        buf = IOBuffer()
        ArchiveScan.write_index(buf, 500_000, cps)
        raw = take!(buf)
        comp = CodecZlib.transcode(CodecZlib.GzipCompressor, raw)
        interval2, cps2 = Zran.read_index(IOBuffer(CodecZlib.transcode(CodecZlib.GzipDecompressor, comp)))
        @test interval2 == 500_000
        @test length(cps2) == length(cps)
        @test all(
            cps[k].comp_off == cps2[k].comp_off && cps[k].unc_off == cps2[k].unc_off &&
                cps[k].bits == cps2[k].bits && cps[k].prev_byte == cps2[k].prev_byte &&
                cps[k].window == cps2[k].window for k in eachindex(cps)
        )
    end
end

@testitem "zran checkpoint captured late in a DEFLATE block (offline)" begin
    using MRITestData
    using MRITestData: Zran
    import CodecZlib
    include(joinpath(pkgdir(MRITestData), "scripts", "archive_scan.jl"))

    # Back-references reach almost a full window back, and each block expands to far more
    # output than one small piece of input yields, so most captures fall inside a block.
    tile = rand(UInt8, 30_000)
    data = reduce(
        vcat, (
            begin
                t = copy(tile)
                t[rand(1:length(t), 300)] .= rand(UInt8, 300)
                t
            end for _ in 1:100
        )
    )
    gz = CodecZlib.transcode(CodecZlib.GzipCompressor, data)

    for delay in (1, 2, 5)    # the output chunk after a new boundary that captures it
        st = ArchiveScan.ScanState()
        boundary, chunk = Ref(-1), Ref(0)
        st.on_output = function (buf, n)
            chunk[] = st.cb_unc_off == boundary[] ? chunk[] + 1 : 1
            boundary[] = st.cb_unc_off
            chunk[] == delay && ArchiveScan.scan_capture!(st)
        end
        for i in 1:2_000:length(gz)
            ArchiveScan.scan_feed!(st, gz[i:min(i + 1_999, end)])
        end
        cps = filter(c -> c.unc_off > 0, ArchiveScan.scan_finish!(st))
        @test length(cps) >= 3
        for c in cps
            @test c.window == data[max(1, c.unc_off - Zran.WINDOW_SIZE + 1):c.unc_off]
            n = min(200_000, length(data) - c.unc_off)
            ex = Zran.ExtractState(c; skip = 0, nbytes = n)
            Zran.extract_feed!(ex, gz[(c.comp_off + 1):end])
            @test ex.out == data[(c.unc_off + 1):(c.unc_off + n)]
        end
    end
end

@testitem "zran extraction checks the tar header (offline)" begin
    using MRITestData
    using MRITestData: TarIO, Zran, _inflate_member
    import CodecZlib
    include(joinpath(pkgdir(MRITestData), "scripts", "archive_scan.jl"))

    function tar_member(name, data)
        h = zeros(UInt8, 512)
        put!(s, at) = copyto!(h, at, codeunits(s), 1, ncodeunits(s))
        put!(name, 1)
        put!(string(length(data); base = 8, pad = 11), 125)
        h[157] = UInt8('0')
        put!(" "^8, 149)
        put!(string(sum(Int, h); base = 8, pad = 6) * "\0", 149)
        return [h; data; zeros(UInt8, mod(-length(data), 512))]
    end
    a, b = rand(UInt8, 3_000), rand(0x00:0x0f, 50_000)
    tar = [tar_member("a.mat", a); tar_member("b.mat", b); zeros(UInt8, 1024)]
    @test TarIO.header_matches(tar[1:512], 3_000)
    @test !TarIO.header_matches(tar[1:512], 3_001)
    @test !TarIO.header_matches(fill(0xff, 512), 3_000)
    @test !TarIO.header_matches(fill(UInt8('x'), 512), 3_000)

    gz = CodecZlib.transcode(CodecZlib.GzipCompressor, tar)
    st = ArchiveScan.ScanState(; on_output = (_, _) -> nothing)
    st.on_output = (_, _) -> ArchiveScan.scan_capture!(st)
    ArchiveScan.scan_feed!(st, gz)
    ck = first(ArchiveScan.scan_finish!(st))
    read_range(first_byte, last_byte) = gz[(first_byte + 1):min(first_byte + 1_000, last_byte + 1, end)]
    offset = 512 + 3_072 + 512
    member(args...) = (io = IOBuffer(); _inflate_member(io, ck, args..., read_range); take!(io))
    @test member(offset, length(b)) == b
    @test member(0, 512) == tar[1:512]
    @test_throws "corrupted data" member(offset + 1, length(b) - 1)
    @test_throws "no valid tar header" member(offset, 10^6)
    @test_throws "expected" member(0, 10^6)
end

@testitem "CMRxRecon-300 tar parsing (offline)" begin
    using MRITestData
    include(joinpath(pkgdir(MRITestData), "scripts", "archive_scan.jl"))

    # Build a tar in memory: two short files plus one whose path exceeds 100 bytes,
    # forcing a GNU/PAX long-name record before its header.
    function tar_block(name, data)
        hdr = zeros(UInt8, 512)
        nb = codeunits(name)
        copyto!(hdr, 1, nb, 1, min(length(nb), 100))
        # size as 11-octal-digit + NUL at offset 124
        oct = string(length(data); base = 8)
        ob = codeunits(lpad(oct, 11, '0'))
        copyto!(hdr, 125, ob, 1, 11)
        hdr[157] = UInt8('0')                       # typeflag: regular file
        copyto!(hdr, 258, codeunits("ustar\0"), 1, 6)
        # checksum: sum of bytes with the checksum field treated as spaces
        for i in 149:156
            hdr[i] = UInt8(' ')
        end
        s = sum(Int, hdr)
        cb = codeunits(string(s; base = 8))
        copyto!(hdr, 149, codeunits(lpad(string(s; base = 8), 6, '0')), 1, 6)
        hdr[155] = 0x00; hdr[156] = UInt8(' ')
        pad = (-length(data)) & 511
        return vcat(hdr, collect(codeunits(String(copy(data)))), zeros(UInt8, pad))
    end

    # GNU long-name ('L') record: payload is the full path; the next header is the file.
    function gnu_longname_block(longpath)
        hdr = zeros(UInt8, 512)
        copyto!(hdr, 1, codeunits("././@LongLink"), 1, 13)
        oct = string(length(longpath) + 1; base = 8)
        copyto!(hdr, 125, codeunits(lpad(oct, 11, '0')), 1, 11)
        hdr[157] = UInt8('L')
        copyto!(hdr, 258, codeunits("ustar "), 1, 6)
        for i in 149:156
            hdr[i] = UInt8(' ')
        end
        copyto!(hdr, 149, codeunits(lpad(string(sum(Int, hdr); base = 8), 6, '0')), 1, 6)
        nameb = vcat(collect(codeunits(longpath)), 0x00)
        pad = (-length(nameb)) & 511
        return vcat(hdr, nameb, zeros(UInt8, pad))
    end

    a = rand(UInt8, 1000)
    b = rand(UInt8, 3000)
    longpath = "TrainingSet/" * repeat("x", 110) * "/cine_lax_ks.mat"
    c = rand(UInt8, 1234)

    tar = UInt8[]
    append!(tar, tar_block("sub/a.mat", a))
    append!(tar, tar_block("sub/b.mat", b))
    append!(tar, gnu_longname_block(longpath))
    append!(tar, tar_block(longpath[1:100], c))   # short name in header; long name overrides
    append!(tar, zeros(UInt8, 1024))               # end-of-archive marker

    members = ArchiveScan.TarMember[]
    ts = ArchiveScan.TarScanner(m -> push!(members, m))
    # feed in small irregular chunks to exercise partial-header buffering
    let i = 1
        while i <= length(tar)
            j = min(i + 91, length(tar))
            ArchiveScan.feed!(ts, view(tar, i:j))
            i = j + 1
        end
    end

    @test length(members) == 3
    byname = Dict(m.path => m for m in members)
    @test haskey(byname, "sub/a.mat") && byname["sub/a.mat"].size == 1000
    @test haskey(byname, "sub/b.mat") && byname["sub/b.mat"].size == 3000
    @test haskey(byname, longpath) && byname[longpath].size == 1234
    # recorded payload offsets point at the exact bytes
    @test tar[(byname["sub/a.mat"].data_offset + 1):(byname["sub/a.mat"].data_offset + 1000)] == a
    @test tar[(byname[longpath].data_offset + 1):(byname[longpath].data_offset + 1234)] == c
end

@testitem "copy of a byte range: blocks that arrive out of order" begin
    using MRITestData: _BLOCK_BYTES, _copy_range

    nbytes = 2 * _BLOCK_BYTES + 1_000
    data = [UInt8(i % 251) for i in 0:(nbytes + 6)]
    function read_range(first_byte, last_byte)
        first_byte == 7 && sleep(0.3)
        return data[(first_byte + 1):(last_byte + 1)]
    end
    io = IOBuffer()
    _copy_range(io, read_range, 7, nbytes)
    @test take!(io) == data[8:end]
    mktemp() do path, file
        _copy_range(file, read_range, 7, nbytes)
        close(file)
        @test read(path) == data[8:end]
    end
end

@testitem "zran: every archive has an index with a checkpoint for every file (network)" tags = [:network] begin
    using MRITestData
    using MRITestData: TARGZ_MEMBER, _checkpoints
    locations = [l for e in find_datasets(offline = true) for l in (e.location, e.calibration) if l !== nothing && l.packing === TARGZ_MEMBER]
    for address in unique(l.address for l in locations)
        first_checkpoint = minimum(c.unc_off for c in _checkpoints(only(unique(l -> l.address, filter(l -> l.address == address, locations)))))
        @test all(l -> l.address != address || l.offset >= first_checkpoint, locations)
    end
end
