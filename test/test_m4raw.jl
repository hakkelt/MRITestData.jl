@testitem "M4Raw catalog (offline)" begin
    using MRITestData
    using MRITestData: _cache_basename

    all_of(f, xs) = all(f, xs)

    @testset "source registration" begin
        @test :m4raw in [s.name for s in list_sources()]
        @test occursin("creativecommons.org", MRITestData._source(:m4raw).terms)
    end

    @testset "catalog loading + fields" begin
        es = find_datasets(; source = :m4raw, offline = true)
        @test !isempty(es)
        @test es isa Vector{DatasetEntry}
        # M4Raw: 0.3 T 4-channel fully-sampled Cartesian brain k-space.
        @test all_of(e -> e.anatomy === :brain, es)
        @test all_of(e -> e.field_strength == 0.3, es)
        @test all_of(e -> e.trajectory === :cartesian, es)
        @test all_of(e -> e.receiver_channels == 4, es)
        @test all_of(e -> e.fully_sampled === true, es)
        @test all_of(e -> e.acquisition_dim == 2, es)
        @test all_of(e -> e.size_bytes !== nothing, es)
        # ids are <set>/<study>_<contrast><rep> with no .h5 extension.
        @test all_of(e -> !endswith(e.id, ".h5"), es)
        @test all_of(e -> occursin('/', e.id), es)
        @test all_of(e -> e.location.packing === MRITestData.ZIP_MEMBER, es)
        @test all_of(e -> occursin(r"^https://zenodo\.org/.*\.zip/content$", e.location.address), es)
        @test all_of(e -> e.location.size == e.size_bytes > 0, es)
    end

    @testset "filters and text" begin
        cart = find_datasets(; source = :m4raw, offline = true, trajectory = :cartesian)
        @test !isempty(cart)
        @test all_of(e -> e.trajectory === :cartesian, cart)
        @test !isempty(find_datasets(; source = :m4raw, anatomy = :brain, offline = true))
    end

    @testset "cache file restores the .h5 extension on the id" begin
        e = find_datasets(; source = :m4raw, offline = true)[1]
        @test !endswith(e.id, ".h5")
        @test _cache_basename(e) == string(e.id, ".h5")
        @test endswith(cache_path(e), string(e.id, ".h5"))
        @test occursin("m4raw", cache_path(e))
    end

    @testset "synthesis of unknown file errors" begin
        # ids absent from the bundled offset map cannot be extracted.
        @test_throws "has no dataset with the id" dataset(:m4raw, "multicoil_val/nope_T199"; offline = true)
        # A known id round-trips through `dataset`.
        e = find_datasets(; source = :m4raw, offline = true)[1]
        @test dataset(:m4raw, e.id; offline = true) === e
    end
end

@testitem "M4Raw transparent load (network)" tags = [:network] begin
    using MRITestData
    using MRIBase: numChannels, AcquisitionData

    es = find_datasets(; source = :m4raw, offline = true)
    @test !isempty(es)
    # Smallest member, pulled via Zenodo ZIP range-extraction + DEFLATE inflate, then
    # converted from fastMRI layout to a cached Cartesian ISMRMRD on first load.
    sm = first(sort(es; by = e -> e.location.stored_bytes))
    raw = mktempdir() do dir
        old = MRITestData.CACHE_DIR[]
        MRITestData.CACHE_DIR[] = dir
        try
            load_ismrmrd(sm)
        finally
            MRITestData.CACHE_DIR[] = old
        end
    end
    @test !isempty(raw.profiles)
    # M4Raw is fully-sampled Cartesian with a 4-channel head coil.
    @test lowercase(get(raw.params, "trajectory", "")) == "cartesian"
    acq = AcquisitionData(raw)
    @test numChannels(acq) == 4
end
