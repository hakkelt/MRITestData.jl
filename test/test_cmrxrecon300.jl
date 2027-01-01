@testitem "CMRxRecon-300 catalog (offline)" begin
    using MRITestData
    using MRITestData: _cache_basename

    @testset "source registration" begin
        @test CMRXRECON300 in list_sources()
        @test MRITestData.source_name(CMRXRECON300) == "cmrxrecon300"
        @test occursin("syn52965326", MRITestData.terms_url(CMRXRECON300))
    end

    @testset "catalog loading + fields (committed DemoData map)" begin
        es = list_datasets(CMRXRECON300; offline = true)
        @test !isempty(es)
        @test es isa Vector{DatasetEntry}
        @test all(e -> e.anatomy === :heart, es)
        @test all(e -> e.vendor === :siemens, es)
        @test all(e -> e.trajectory === :cartesian, es)
        # Since _calib entries are merged into the main entry, they no longer appear separately.
        # IDs drop the _ks or _calib extension.
        @test all(e -> e.fully_sampled === false, es)
        @test all(e -> e.acceleration == 3.0, es)
        @test all(e -> e.cohort === :volunteer, es)
        @test all(e -> haskey(e.locator, "calib_path"), es)
        @test all(e -> !endswith(e.id, ".mat"), es)   # ids drop the .mat extension
        @test all(e -> !endswith(e.id, "_ks"), es)
        @test all(e -> !endswith(e.id, "_calib"), es)
        @test all(e -> e.url == "", es)
        # every entry carries the coordinates the zran engine needs
        @test all(e -> haskey(e.locator, "set"), es)
        @test all(e -> haskey(e.locator, "data_offset"), es)
        @test all(e -> haskey(e.locator, "size"), es)
        @test all(e -> e.approx_size_bytes == e.locator["size"], es)
    end

    @testset "DemoData members + metadata" begin
        es = list_datasets(CMRXRECON300; offline = true)
        ks = first(filter(e -> endswith(e.id, "t2map"), es))
        @test get(ks.locator, "set", "") == "DemoData"
        @test ks.subject_id == "P001"
        @test ks.contrast === :t2
        @test ks.quantitative === true
        @test ks.locator["data_offset"] isa Int && ks.locator["size"] isa Int
        @test get(ks.locator, "mat_file", "") == "t2map_ks.mat"   # original filename retained
        # calibration members are merged
        @test haskey(ks.locator, "calib_path")
        @test haskey(ks.locator, "calib_data_offset")
        @test haskey(ks.locator, "calib_size")
    end

    @testset "filtering + query" begin
        t2 = query(; sources = CMRXRECON300, contrast = :t2, offline = true)
        @test !isempty(t2)
        @test all(e -> e.contrast === :t2, t2)
        @test !isempty(query(; sources = CMRXRECON300, text = "cine", offline = true))
    end

    @testset "cache file restores the .mat extension on the id" begin
        e = list_datasets(CMRXRECON300; offline = true)[1]
        @test !endswith(e.id, ".mat")
        @test _cache_basename(CMRXRECON300, e) == string(e.id, ".mat")
        @test endswith(cache_path(e), string(e.id, ".mat"))
        @test occursin("cmrxrecon300", cache_path(e))
    end

    @testset "synthesis of unknown file errors" begin
        @test_throws ErrorException dataset(CMRXRECON300, "DemoData/Nope/x"; offline = true)
        e = list_datasets(CMRXRECON300; offline = true)[1]
        @test dataset(CMRXRECON300, e.id; offline = true).entry.id == e.id
    end
end

@testitem "CMRxRecon-300 sampling mask from undersampled k-space (offline)" begin
    using MRITestData
    using MRITestData: _cmrxrecon_sampling_mask, _cmrxrecon_to_ismrmrd

    nx, ny, nc, nz, nt = 12, 18, 4, 2, 3
    # zero-filled R=3 undersampled k-space (every 3rd ky line acquired), like CMRxRecon-300
    k = zeros(ComplexF32, nx, ny, nc, nz, nt)
    acquired = 3:3:ny
    for t in 1:nt, ky in acquired
        k[:, ky, :, :, t] .= ComplexF32(t + ky)   # nonzero on acquired lines only
    end

    mask = _cmrxrecon_sampling_mask(k)
    @test size(mask) == (nx, ny, nt)
    for t in 1:nt
        @test findall(vec(any(mask[:, :, t]; dims = 1))) == collect(acquired)
    end

    # The derived mask must drive the ISMRMRD to emit only the acquired lines (not all ny).
    dest = tempname() * ".h5"
    _cmrxrecon_to_ismrmrd(k, mask, dest)
    raw = load_raw(dest)
    ky0 = sort(unique(Int(p.head.idx.kspace_encode_step_1) + 1 for p in raw.profiles if Int(p.head.idx.contrast) == 0))
    @test ky0 == collect(acquired)
    @test length(raw.profiles) == length(acquired) * nz * nt
end

@testitem "CMRxRecon-300 calibration lines merged into the imaging grid (offline)" begin
    using MRITestData
    using MRITestData: _cmrxrecon_sampling_mask, _cmrxrecon_to_ismrmrd, _cmrxrecon_calib_offset
    using MRIBase: MRIBase, ACQ_IS_PARALLEL_CALIBRATION, ACQ_IS_PARALLEL_CALIBRATION_AND_IMAGING

    nx, ny, nc, nz, nt, ncal = 8, 24, 2, 2, 3, 6
    full = randn(ComplexF64, nx, ny, nc, nz, nt)
    acquired = 3:3:ny                      # R = 3, 1-based ky
    k = zeros(ComplexF64, nx, ny, nc, nz, nt)
    k[:, acquired, :, :, :] .= full[:, acquired, :, :, :]
    k[:, :, :, 1, 3] .= 0                  # slice 1 has no data in frame 3
    offset = 11                            # calib line j is ky j + 11, not centered (9)
    @test offset != div(ny, 2) - div(ncal, 2)
    c = full[:, (1:ncal) .+ offset, :, :, :]
    c[:, :, :, :, 1] .= 0                  # no calibration data in frame 1
    c[:, :, :, 2, 3] .= 0                  # nor for slice 2 in frame 3

    @test _cmrxrecon_calib_offset(k, c) == offset

    dest = tempname() * ".h5"
    _cmrxrecon_to_ismrmrd(k, _cmrxrecon_sampling_mask(k), dest; calib_data = c)
    raw = load_raw(dest)
    key(p) = (Int(p.head.idx.kspace_encode_step_1) + 1, Int(p.head.idx.slice) + 1, Int(p.head.idx.contrast) + 1)
    @test allunique(key.(raw.profiles))    # no line is written twice

    is_cal(p) = p.head.flags & ACQ_IS_PARALLEL_CALIBRATION != 0
    is_cai(p) = p.head.flags & ACQ_IS_PARALLEL_CALIBRATION_AND_IMAGING != 0
    steps(pred, z, t) = sort([key(p)[1] for p in raw.profiles if pred(p) && key(p)[2:3] == (z, t)])
    calib_kys = collect((1:ncal) .+ offset)                    # 12:17
    # Every slice of a frame has the same steps; a frame's ACS lines are those any slice has.
    for t in 1:nt, z in 1:nz
        calib = t == 1 ? Int[] : calib_kys
        @test steps(p -> !is_cal(p), z, t) == collect(acquired)
        @test steps(is_cai, z, t) == intersect(acquired, calib)
        @test steps(is_cal, z, t) == setdiff(calib, acquired)
    end
    @test !any(p -> is_cal(p) && is_cai(p), raw.profiles)
    # calibration-only profiles carry the Calib data, merged ones the (identical) imaging data
    for p in raw.profiles
        ky, z, t = key(p)
        expected = (z, t) == (1, 3) && !is_cal(p) || (z, t) == (2, 3) && is_cal(p) ?
            zeros(ComplexF32, nx, nc) : ComplexF32.(full[:, ky, :, z, t])
        @test p.data == expected
    end

    # MRIBase reads every slice of a contrast through the first slice's sampling pattern.
    @test MRIBase.AcquisitionData(raw) isa MRIBase.AcquisitionData
    acs = deepcopy([p for p in raw.profiles if is_cal(p) || is_cai(p)])
    foreach(p -> (p.head.flags &= ~ACQ_IS_PARALLEL_CALIBRATION), acs)
    @test MRIBase.AcquisitionData(MRIBase.RawAcquisitionData(raw.params, acs)) isa MRIBase.AcquisitionData
end

@testitem "CMRxRecon-300 calibration scan that is not a copy of imaging lines (offline)" begin
    using MRITestData
    using MRITestData: _cmrxrecon_sampling_mask, _cmrxrecon_to_ismrmrd, _cmrxrecon_calib_offset,
        _cmrxrecon_calib_alignment
    using MRIBase: ACQ_IS_PARALLEL_CALIBRATION, ACQ_IS_PARALLEL_CALIBRATION_AND_IMAGING

    # k-space whose energy peaks at the centre (x0, y0), with a per-coil complex weight.
    nx, ny, nc, nz, nt = 32, 24, 2, 2, 3
    w = [(ci + z) * cis(ci + 2z) for ci in 1:nc, z in 1:nz]
    blob(x, y, x0, y0) = exp(-((x - x0)^2 / 18 + (y - y0)^2 / 8))
    x0, y0 = nx ÷ 2 + 1, ny ÷ 2 + 1
    k = zeros(ComplexF64, nx, ny, nc, nz, nt)
    for t in 1:nt, z in 1:nz, ci in 1:nc, y in 2:2:ny, x in 1:nx
        k[x, y, ci, z, t] = t * w[ci, z] * blob(x, y, x0, y0)
    end

    # Separate calibration scan: 8 lines, a 12-sample readout stored at samples 3:14 of the
    # nx buffer, its centre at sample 9 and line 4 (centering would put it at line 5).
    ncal, support, cx, cy = 8, 3:14, 9, 4
    c = zeros(ComplexF64, nx, ncal, nc, nz, nt)
    for t in 1:nt, z in 1:nz, ci in 1:nc, j in 1:ncal, x in support
        c[x, j, ci, z, t] = 0.5 * w[ci, z] * blob(x, j, cx, cy)
    end
    dx, dy = x0 - cx, y0 - cy
    @test dy != div(ny, 2) - div(ncal, 2)
    @test _cmrxrecon_calib_offset(k, c) === nothing
    @test _cmrxrecon_calib_alignment(k, c) == (dx, dy)

    # The scan is the same in every frame, so it is written once per slice, as contrast 0.
    dest = tempname() * ".h5"
    _cmrxrecon_to_ismrmrd(k, _cmrxrecon_sampling_mask(k), dest; calib_data = c)
    raw = load_raw(dest)
    cal = [p for p in raw.profiles if p.head.flags & ACQ_IS_PARALLEL_CALIBRATION != 0]
    @test length(cal) == ncal * nz
    @test all(p -> p.head.idx.contrast == 0, cal)
    @test sort(unique(Int(p.head.idx.slice) for p in cal)) == collect(0:(nz - 1))
    @test length(raw.profiles) == length(cal) + (ny ÷ 2) * nz * nt
    @test !any(p -> p.head.flags & ACQ_IS_PARALLEL_CALIBRATION_AND_IMAGING != 0, raw.profiles)
    @test sort(unique(Int(p.head.idx.kspace_encode_step_1) for p in cal)) == collect((1:ncal) .+ (dy - 1))
    # Calibration sample x of line j sits at readout sample x + dx of step j + dy.
    for p in cal
        j = Int(p.head.idx.kspace_encode_step_1) + 1 - dy
        z, t = Int(p.head.idx.slice) + 1, Int(p.head.idx.contrast) + 1
        @test size(p.data) == (nx, nc)
        @test p.data[support .+ dx, :] == ComplexF32.(c[support, j, :, z, t])
        @test iszero(p.data[setdiff(1:nx, support .+ dx), :])
    end

    # A scan that differs between frames keeps one copy per slice and frame.
    cv = copy(c)
    cv[:, :, :, :, 2] .*= 2
    @test _cmrxrecon_calib_alignment(k, cv) == (dx, dy)
    dest = tempname() * ".h5"
    _cmrxrecon_to_ismrmrd(k, _cmrxrecon_sampling_mask(k), dest; calib_data = cv)
    cal = [p for p in load_raw(dest).profiles if p.head.flags & ACQ_IS_PARALLEL_CALIBRATION != 0]
    @test length(cal) == ncal * nz * nt
    for p in cal
        j = Int(p.head.idx.kspace_encode_step_1) + 1 - dy
        z, t = Int(p.head.idx.slice) + 1, Int(p.head.idx.contrast) + 1
        @test p.data[support .+ dx, :] == ComplexF32.(cv[support, j, :, z, t])
    end
end

@testitem "CMRxRecon-300 frames holding consecutive phase-encode ranges are refused (offline)" begin
    using MRITestData
    using MRITestData: _cmrxrecon_sampling_mask, _cmrxrecon_to_ismrmrd, _cmrxrecon_split_ky_ranges

    nx, ny, nc, nz, nt = 8, 24, 2, 3, 3
    blocks = (3:3:9, 12:3:15, 18:3:21)     # frame t carries only the lines of blocks[t]
    k = zeros(ComplexF64, nx, ny, nc, nz, nt)
    for t in 1:nt
        k[:, blocks[t], :, :, t] .= randn(ComplexF64, nx, length(blocks[t]), nc, nz)
    end
    k[:, :, :, nz, 2] .= 0                 # the last slice misses a frame
    @test _cmrxrecon_split_ky_ranges(k) == [3:9, 12:15, 18:21]
    @test_throws "consecutive phase-encode ranges" _cmrxrecon_to_ismrmrd(
        k, _cmrxrecon_sampling_mask(k), tempname() * ".h5",
    )

    # A k-t pattern whose frames sample interleaved lines is a valid series.
    kt = zeros(ComplexF64, nx, ny, nc, nz, nt)
    for t in 1:nt
        kt[:, t:3:ny, :, :, t] .= randn(ComplexF64, nx, length(t:3:ny), nc, nz)
    end
    @test _cmrxrecon_split_ky_ranges(kt) === nothing
end

@testitem "CMRxRecon-300 conversion is cached under a versioned name (offline)" begin
    using MRITestData
    using MRITestData: CACHE_DIR, cache_path, _write_meta, _sha256_hex, _CMRXRECON_ISMRMRD_VERSION
    using MAT
    using MRIBase: ACQ_IS_PARALLEL_CALIBRATION_AND_IMAGING

    mktempdir() do tmp
        old = CACHE_DIR[]
        CACHE_DIR[] = tmp
        try
            e = first(list_datasets(CMRXRECON300; offline = true))
            nx, ny, nc, nz, nt, ncal = 6, 12, 2, 1, 2, 4
            full = randn(ComplexF64, nx, ny, nc, nz, nt)
            k = zeros(ComplexF64, nx, ny, nc, nz, nt)
            k[:, 1:2:ny, :, :, :] .= full[:, 1:2:ny, :, :, :]
            path = cache_path(e)
            mkpath(dirname(path))
            matwrite(path, Dict("Recon_ks" => k, "Calib" => full[:, 5:8, :, :, :]))
            _write_meta(e, path, _sha256_hex(path))
            stem = first(splitext(path))
            touch(stem * ".h5")            # a conversion cached under an older name is not reused

            converted = MRITestData._ismrmrd_path(e.source, e)
            @test converted == string(stem, "__mrd_v", _CMRXRECON_ISMRMRD_VERSION, ".h5")
            raw = load_raw(e)
            @test count(p -> p.head.flags & ACQ_IS_PARALLEL_CALIBRATION_AND_IMAGING != 0, raw.profiles) == 2 * nt
            @test filesize(stem * ".h5") == 0

            # Reused while the download stays the same, made again once it is replaced.
            first_mtime = mtime(converted)
            @test MRITestData._ismrmrd_path(e.source, e) == converted
            @test mtime(converted) == first_mtime
            k[:, 2, :, :, :] .= full[:, 2, :, :, :]
            sleep(0.05)
            matwrite(path, Dict("Recon_ks" => k, "Calib" => full[:, 5:8, :, :, :]))
            _write_meta(e, path, _sha256_hex(path))
            nprofiles = length(raw.profiles)
            @test length(load_raw(e).profiles) > nprofiles
        finally
            CACHE_DIR[] = old
        end
    end
end

@testitem "CMRxRecon-300 zran random access (offline)" begin
    using MRITestData
    using MRITestData: Zran
    import CodecZlib

    # Moderately compressible, multi-block data so the scan captures several checkpoints
    # with non-trivial back-references (so the 32 KiB dictionary actually matters).
    data = rand(0x00:0x3f, 4_000_000)
    gz = CodecZlib.transcode(CodecZlib.GzipCompressor, data)

    collected = UInt8[]
    st = Zran.ScanState()
    # Capture a checkpoint at the start of every chunk (every block boundary), mimicking
    # the indexer's per-file `scan_capture!` calls; the first lands at the stream start.
    st.on_output = (buf, n) -> (Zran.scan_capture!(st); append!(collected, view(buf, 1:n)))
    # feed in irregular chunks to exercise the cross-chunk prev_byte bookkeeping
    let i = 1
        while i <= length(gz)
            j = min(i + 137_000, length(gz))
            Zran.scan_feed!(st, view(gz, i:j))
            i = j + 1
        end
    end
    cps = Zran.scan_finish!(st)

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
        Zran.write_index(buf, 500_000, cps)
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
        st = Zran.ScanState()
        boundary, chunk = Ref(-1), Ref(0)
        st.on_output = function (buf, n)
            chunk[] = st.cb_unc_off == boundary[] ? chunk[] + 1 : 1
            boundary[] = st.cb_unc_off
            chunk[] == delay && Zran.scan_capture!(st)
        end
        for i in 1:2_000:length(gz)
            Zran.scan_feed!(st, gz[i:min(i + 1_999, end)])
        end
        cps = filter(c -> c.unc_off > 0, Zran.scan_finish!(st))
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
    using MRITestData: TarIO, Zran, _zran_extract
    import CodecZlib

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
    st = Zran.ScanState(; on_output = (_, _) -> nothing)
    st.on_output = (_, _) -> Zran.scan_capture!(st)
    Zran.scan_feed!(st, gz)
    ck = first(Zran.scan_finish!(st))
    read_block(pos) = gz[(pos + 1):min(pos + 1_000, end)]
    e = first(list_datasets(CMRXRECON300; offline = true))
    offset = 512 + 3_072 + 512
    @test _zran_extract(e, ck, offset, length(b), read_block; progress = false) == b
    @test _zran_extract(e, ck, 0, 512, read_block; progress = false) == tar[1:512]
    @test_throws "corrupted data" _zran_extract(e, ck, offset + 1, length(b) - 1, read_block; progress = false)
    @test_throws "expected" _zran_extract(e, ck, offset, 10^6, read_block; progress = false)
end

@testitem "CMRxRecon-300 tar parsing (offline)" begin
    using MRITestData
    using MRITestData: TarIO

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

    members = TarIO.TarMember[]
    ts = TarIO.TarScanner(m -> push!(members, m))
    # feed in small irregular chunks to exercise partial-header buffering
    let i = 1
        while i <= length(tar)
            j = min(i + 91, length(tar))
            TarIO.feed!(ts, view(tar, i:j))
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

@testitem "CMRxRecon-300 transparent load — DemoData (network)" tags = [:network] begin
    using MRITestData

    if isempty(get_synapse_token())
        @test_skip "no Synapse token configured"
    else
        mktempdir() do tmp
            old = MRITestData.CACHE_DIR[]
            MRITestData.CACHE_DIR[] = tmp
            try
                es = list_datasets(CMRXRECON300; offline = true)
                # the smallest Demo k-space member, fetched via the zran engine + HTTP range requests
                ks = argmin(e -> e.approx_size_bytes, filter(e -> startswith(e.id, "DemoData/"), es))
                path = download_dataset(ks; progress = false)
                @test filesize(path) == ks.approx_size_bytes
                @test haskey(MRITestData.load_mat(path), "Recon_ks")
                raw = load_raw(ks)
                @test lowercase(get(raw.params, "trajectory", "")) == "cartesian"
                @test !isempty(raw.profiles)
            finally
                MRITestData.CACHE_DIR[] = old
            end
        end
    end
end
