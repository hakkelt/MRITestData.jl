@testitem "USC Speech catalog (offline)" begin
    using MRITestData
    using MRITestData: _cache_basename

    all_of(f, xs) = all(f, xs)

    @testset "source registration" begin
        @test :usc_speech in [s.name for s in list_sources()]
        @test occursin("creativecommons.org", MRITestData._source(:usc_speech).terms)
    end

    @testset "catalog loading + fields" begin
        es = find_datasets(; source = :usc_speech, offline = true)
        @test !isempty(es)
        @test es isa Vector{DatasetEntry}
        # USC SPAN: GE 1.5 T 8-channel spiral pharynx/larynx (vocal tract) rtMRI.
        @test all_of(e -> e.anatomy === :pharynx_larynx, es)
        @test all_of(e -> e.vendor === :ge, es)
        @test all_of(e -> e.field_strength == 1.5, es)
        @test all_of(e -> e.trajectory === :spiral, es)
        @test all_of(e -> e.receiver_channels == 8, es)
        @test all_of(e -> e.acquisition_dim == 2, es)
        @test all_of(e -> e.size_bytes !== nothing, es)
        # ids are subject/2drt/<stimulus>_r<rep> paths with no .h5 extension or raw/ folder.
        @test all_of(e -> !endswith(e.id, ".h5"), es)
        @test all_of(e -> !occursin("/raw/", e.id), es)
        @test all_of(e -> startswith(e.id, "sub"), es)
        @test all_of(e -> e.location.packing === MRITestData.ZIP_MEMBER, es)
        @test all_of(e -> e.location.address == "https://ndownloader.figshare.com/files/26378810", es)
        @test all_of(e -> e.location.size == e.size_bytes > 0, es)
    end

    @testset "metadata from CSV columns" begin
        es = find_datasets(; source = :usc_speech, offline = true)
        e = first(filter(e -> e.id == "sub001/2drt/01_vcv1_r1", es))
        @test e.subject_id == "sub001"
        @test e.protocol_name == "01_vcv1"
        @test e.repetition == 1
    end

    @testset "filters and text" begin
        sp = find_datasets(; source = :usc_speech, offline = true, trajectory = :spiral)
        @test !isempty(sp)
        @test all_of(e -> e.trajectory === :spiral, sp)
        @test !isempty(find_datasets(; source = :usc_speech, text = "vcv1", offline = true))
    end

    @testset "cache file restores the .h5 extension on the id" begin
        e = find_datasets(; source = :usc_speech, offline = true)[1]
        @test !endswith(e.id, ".h5")
        @test _cache_basename(e) == string(e.id, ".h5")
        @test endswith(cache_path(e), string(e.id, ".h5"))
        @test occursin("usc_speech", cache_path(e))
    end

end

@testitem "USC Speech transparent load (network)" tags = [:network] begin
    using MRITestData
    import MRIBase

    es = find_datasets(; source = :usc_speech, offline = true)
    @test !isempty(es)
    # Smallest member, pulled via figshare ZIP range-extraction + DEFLATE inflate.
    fs = first(sort(es; by = e -> e.location.stored_bytes))
    raw = mktempdir() do dir
        old = MRITestData.CACHE_DIR[]
        MRITestData.CACHE_DIR[] = dir
        try
            load_ismrmrd(fs)
        finally
            MRITestData.CACHE_DIR[] = old
        end
    end
    @test !isempty(raw.profiles)
    # USC 2drt is a 13-interleaf spiral acquisition — not Cartesian.
    @test lowercase(get(raw.params, "trajectory", "")) != "cartesian"
    # The exporter writes `sample_time_us = 0`; `load_ismrmrd` fills in the 4 µs dwell time the
    # header implies (2520 µs of readout over 630 samples), without which building the
    # trajectory throws "range step cannot be zero".
    @test all(p -> p.head.sample_time_us ≈ 4.0f0, raw.profiles)
    @test maximum(MRIBase.trajectory(raw).times) > 0
end
