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
        @test haskey(e.locator, "tar_data_offset")
        @test haskey(e.locator, "file_size")
        @test haskey(e.locator, "archive")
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

@testitem "FastMRI: download + load (network)" tags = [:network] begin
    using MRITestData
    using MRIBase
    using Dates: now, UTC
    # Requires:
    #   1. set_fastmri_urls!(email_text) called previously with valid credentials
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
