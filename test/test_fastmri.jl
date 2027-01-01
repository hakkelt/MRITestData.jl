@testitem "FastMRI: parse email URLs" tags = [] begin
    using MRITestData
    # Unit-test the parser behind set_fastmri_urls! directly, so the test exercises the
    # shipped regex rather than a copy of it and stays free of Preferences side effects.

    sample_email = """
    Dear Researcher,

    Your fastMRI data download request has been approved.

    curl -C - "https://fastmri-dataset.s3.amazonaws.com/knee_singlecoil_train.tar.xz?AWSAccessKeyId=AKIATEST&Expires=9999999999&Signature=abc123" --output knee_singlecoil_train.tar.xz
    curl -C - "https://fastmri-dataset.s3.amazonaws.com/knee_multicoil_train.tar.xz?AWSAccessKeyId=AKIATEST&Expires=9999999999&Signature=def456" --output knee_multicoil_train.tar.xz
    curl -C - "https://fastmri-dataset.s3.amazonaws.com/brain_multicoil_train.tar.xz?AWSAccessKeyId=AKIATEST&Expires=9999999999&Signature=ghi789" --output brain_multicoil_train.tar.xz
    """

    urls, expires = MRITestData._parse_fastmri_email(sample_email)

    @test length(urls) == 3
    @test haskey(urls, "knee_singlecoil_train.tar.xz")
    @test haskey(urls, "knee_multicoil_train.tar.xz")
    @test haskey(urls, "brain_multicoil_train.tar.xz")
    @test contains(urls["knee_singlecoil_train.tar.xz"], "Signature=abc123")
    @test contains(urls["knee_multicoil_train.tar.xz"], "Signature=def456")
    @test expires == 9999999999
end

@testitem "FastMRI: parse fails on empty input" tags = [] begin
    using MRITestData
    @test_throws ArgumentError MRITestData._parse_fastmri_email("no curl commands here")
    @test_throws ArgumentError MRITestData._parse_fastmri_email("")
end

@testitem "FastMRI: catalog (offline)" tags = [] begin
    using MRITestData
    entries = list_datasets(FASTMRI; offline = true)
    @test entries isa Vector{DatasetEntry}
    # If the map has been populated by scripts/index_fastmri.jl, entries will be non-empty.
    # If only the placeholder header row is present, the catalog is empty — both are valid.
    if !isempty(entries)
        e = first(entries)
        @test e.source === FASTMRI
        @test e.trajectory === :cartesian
        @test !isempty(e.id)
        @test all(e -> e.location.access === MRITestData.SIGNED_URL, entries)
        @test all(entries) do e
            xz = e.anatomy in (:knee, :brain)
            e.location.packing === (xz ? MRITestData.TARXZ_MEMBER : MRITestData.TARGZ_MEMBER)
        end
        # Every gzip archive has an index.
        gz = unique(e.location.address for e in entries if e.location.packing === MRITestData.TARGZ_MEMBER)
        locations = (MRITestData.FileLocation(a; access = MRITestData.SIGNED_URL) for a in gz)
        @test all(isfile ∘ MRITestData._checkpoint_path, locations)
    end
end

@testitem "FastMRI: single-coil receiver_channels is inferred as 1" tags = [] begin
    using MRITestData
    entries = list_datasets(FASTMRI; offline = true)
    singlecoil = filter(e -> e.coil_data === :derived, entries)
    multicoil = filter(e -> e.coil_data === :original && e.anatomy === :knee, entries)
    if !isempty(singlecoil)
        @test all(e -> e.receiver_channels == 1, singlecoil)
    end
    # Multicoil (raw) rows are unaffected — channel count still unknown.
    if !isempty(multicoil)
        @test all(e -> e.receiver_channels === nothing, multicoil)
    end
end

@testitem "FastMRI: breast subjects are numbered by patient" tags = [] begin
    using MRITestData
    breast = filter(e -> e.anatomy === :breast, list_datasets(FASTMRI; offline = true))
    @test length(breast) == 100
    @test length(unique(e.subject_id for e in breast)) == 50
    @test all(e -> parse(Int, e.subject_id) == parse(Int, match(r"breast_(\d+)_\d+$", e.id)[1]), breast)
end

@testitem "FastMRI: only masked test files are undersampled" tags = [] begin
    using MRITestData
    test = filter(
        e -> e.anatomy in (:knee, :brain) && e.split === :test, list_datasets(FASTMRI; offline = true),
    )
    full = filter(e -> startswith(e.id, "multicoil_test_full/"), test)
    @test length(full) == 558
    @test all(e -> e.fully_sampled === (e in full), test)
end

@testitem "FastMRI: brain contrast is read from the file name" tags = [] begin
    using MRITestData
    brain = filter(e -> e.anatomy === :brain, list_datasets(FASTMRI; offline = true))
    @test !any(e -> e.contrast === :unknown, brain)
    for (token, contrast, agent) in (
            ("AXT1POST", :t1, true), ("AXT1PRE", :t1, false), ("AXT1", :t1, false),
            ("AXT2", :t2, nothing), ("AXFLAIR", :fluid_attenuated, nothing),
        )
        es = filter(e -> occursin("_$(token)_", e.id), brain)
        @test !isempty(es)
        @test all(e -> e.contrast === contrast && e.contrast_agent === agent, es)
    end
end

@testitem "FastMRI: source metadata" tags = [] begin
    using MRITestData
    @test MRITestData.source_name(FASTMRI) == "fastmri"
    @test contains(MRITestData.terms_url(FASTMRI), "fastmri.med.nyu.edu")
    @test FASTMRI in list_sources()
end

@testitem "FastMRI: missing credentials error" tags = [] begin
    using MRITestData
    # A filename that will certainly not have a stored URL.
    name = "__nonexistent_test_archive_$(rand(UInt32))__.tar.xz"
    @test_throws ErrorException MRITestData.get_fastmri_url(name)
    try
        MRITestData.get_fastmri_url(name)
    catch e
        @test occursin("fastmri.med.nyu.edu", sprint(showerror, e))
    end
end

@testitem "FastMRI: fastmri_url_expires type" tags = [] begin
    using MRITestData
    using Dates: DateTime
    # The return is always either `nothing` or a `DateTime` — never some other type.
    result = MRITestData.fastmri_url_expires()
    @test result === nothing || result isa DateTime
end

@testitem "FastMRI: prostate and breast conversion (offline)" tags = [] begin
    using MRITestData
    using MRITestData: CACHE_DIR, cache_path, _write_meta
    const HDF5 = MRITestData.HDF5

    function header(; enc, recon, limits)
        size_xml(s) = "<matrixSize><x>$(s[1])</x><y>$(s[2])</y><z>1</z></matrixSize>"
        fov_xml(f) = "<fieldOfView_mm><x>$(f[1])</x><y>$(f[2])</y><z>3.0</z></fieldOfView_mm>"
        return """<ismrmrdHeader><acquisitionSystemInformation><systemVendor>SIEMENS</systemVendor>
        <systemModel>Vida</systemModel><systemFieldStrength_T>2.893620</systemFieldStrength_T>
        </acquisitionSystemInformation><experimentalConditions>
        <H1resonanceFrequency_Hz>123201823</H1resonanceFrequency_Hz></experimentalConditions>
        <encoding><encodedSpace>$(size_xml(enc[1]))$(fov_xml(enc[2]))</encodedSpace>
        <reconSpace>$(size_xml(recon[1]))$(fov_xml(recon[2]))</reconSpace>
        <encodingLimits><kspace_encoding_step_1><minimum>$(limits[1])</minimum>
        <maximum>$(limits[2])</maximum><center>$(limits[3])</center></kspace_encoding_step_1>
        </encodingLimits></encoding></ismrmrdHeader>"""
    end
    function load_synthetic(e, kspace, xml = nothing)
        path = cache_path(e)
        mkpath(dirname(path))
        HDF5.h5open(path, "w") do h
            h["kspace"] = kspace
            xml === nothing || (h["ismrmrd_header"] = xml)
        end
        _write_meta(e, path, "")
        return load_raw(e)
    end
    entries = list_datasets(FASTMRI; offline = true)
    find_entry(pred) = entries[findfirst(pred, entries)]

    mktempdir() do tmp
        old = CACHE_DIR[]
        CACHE_DIR[] = tmp
        try
            @testset "the images of a diffusion file stay separate" begin
                e = find_entry(e -> e.anatomy === :prostate && e.contrast === :diffusion)
                k = zeros(ComplexF32, 12, 8, 2, 3, 4)     # (ky, kx, coil, slice, image)
                k[2:2:12, :, :, :, :] .= randn(ComplexF32, 6, 8, 2, 3, 4)
                xml = header(; enc = ((8, 24), (400.0, 200.0)), recon = ((4, 10), (200.0, 200.0)), limits = (0, 11, 6))
                raw = load_synthetic(e, k, xml)
                @test length(raw.profiles) == 6 * 3 * 4
                for p in raw.profiles
                    i = p.head.idx
                    @test p.data == k[i.kspace_encode_step_1 + 1, :, :, i.slice + 1, i.repetition + 1]
                end
                # 12 stored lines of 20 mm / 10 pixels.
                @test raw.params["encodedSize"][1:2] == [8, 12]
                @test raw.params["encodedFOV"][1:2] ≈ [400, 240]
                @test raw.params["systemVendor"] == "SIEMENS"
                @test raw.params["systemModel"] == "Vida"
                @test raw.params["systemFieldStrength_T"] ≈ 2.89362
                @test raw.params["H1resonanceFrequency_Hz"] == 123201823
            end

            @testset "T2 averages are combined line by line" begin
                e = find_entry(e -> e.anatomy === :prostate && e.contrast === :t2)
                full = randn(ComplexF32, 12, 8, 2, 3)
                k = zeros(ComplexF32, 12, 8, 2, 3, 3)
                for (t, lines) in ((1, 2:2:12), (2, 1:2:11), (3, 2:2:12))
                    k[lines, :, :, :, t] .= full[lines, :, :, :]
                end
                raw = load_synthetic(e, k)
                @test length(raw.profiles) == 12 * 3
                @test all(raw.profiles) do p
                    p.data ≈ full[p.head.idx.kspace_encode_step_1 + 1, :, :, p.head.idx.slice + 1]
                end
            end

            @testset "breast partitions are encoded along kz" begin
                e = find_entry(e -> e.anatomy === :breast)
                k = randn(83, 2, 8, 5, 2)                 # (partition, coil, kx, spoke, re/im)
                raw = load_synthetic(e, k)
                @test length(raw.profiles) == 83 * 5
                @test all(p -> p.head.idx.slice == 0 && size(p.traj) == (3, 8), raw.profiles)
                for p in raw.profiles
                    z = Int(p.head.idx.kspace_encode_step_2)
                    @test all(≈((z - 31) / 192), p.traj[3, :])
                    spoke = p.head.idx.kspace_encode_step_1 + 1
                    @test p.data ≈ permutedims(complex.(k[z + 1, :, :, spoke, 1], k[z + 1, :, :, spoke, 2]))
                end
                limits = raw.params["enc_lim_kspace_encoding_step_2"]
                @test (limits.minimum, limits.maximum, limits.center) == (0, 82, 31)
                # No header in the file: a Siemens 3 T magnet resonates at 123.2 MHz.
                @test raw.params["H1resonanceFrequency_Hz"] ≈ 123.2e6 rtol = 1.0e-3
                @test raw.params["encodedSize"] == raw.params["encodedFOV"] == [8, 8, 192]
            end
        finally
            CACHE_DIR[] = old
        end
    end
end

@testitem "FastMRI: download + load (network)" tags = [:network] begin
    using MRITestData
    using MRIBase
    using Dates: now, UTC
    # Requires:
    #   1. set_fastmri_urls!(email_text) called with valid credentials
    #   2. data/fastmri_map.csv populated by scripts/index_fastmri.jl
    entries = list_datasets(FASTMRI; offline = true)
    if isempty(entries)
        @warn "FastMRI network test skipped: data/fastmri_map.csv is empty (run scripts/index_fastmri.jl first)"
    elseif something(fastmri_url_expires(), now(UTC)) <= now(UTC)
        @test_skip "no valid fastMRI download links stored"
    else
        e = first(entries)
        path = download_dataset(e; progress = false)
        @test isfile(path)
        @test filesize(path) > 0
        raw = load_raw(e)
        @test raw isa MRIBase.RawAcquisitionData
        @test length(raw.profiles) > 0
    end
end
