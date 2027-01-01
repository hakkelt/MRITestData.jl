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
    using MRITestData: CACHE_DIR, cache_path, _write_meta, _sha256_hex, _ISMRMRD_VERSION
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
            @test converted == string(stem, "__mrd_v", _ISMRMRD_VERSION, ".h5")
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
