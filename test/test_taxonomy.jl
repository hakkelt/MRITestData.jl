@testitem "taxonomy: every entry of every source obeys the controlled vocabularies" begin
    using MRITestData

    # The regression net for the committed maps: a typo in a map value would already fail
    # at parse time (DatasetEntry's inner constructor validates), and this test names it.
    for s in list_sources(), e in find_datasets(; source = s.name, offline = true)
        for (value, vocabulary) in (
                (e.anatomy, ANATOMIES), (e.contrast, CONTRASTS), (e.trajectory, TRAJECTORIES),
                (e.coil_data, COIL_DATA), (e.cardiac_sync, CARDIAC_SYNC), (e.echo_type, ECHO_TYPES),
                (e.cohort, COHORTS), (e.split, SPLITS), (e.orientation, ORIENTATIONS),
                (e.undersampling_pattern, UNDERSAMPLING_PATTERNS),
            )
            value === nothing || @test value in vocabulary
        end
    end
    # A vocabulary has no second way to say "unknown".
    @test !any(v -> :unknown in v, (ANATOMIES, CONTRASTS, TRAJECTORIES))
end

@testitem "taxonomy: DatasetEntry rejects an out-of-vocabulary value" begin
    using MRITestData

    @test_throws ArgumentError DatasetEntry(;
        source = :ocmr, id = "x", name = "x", location = MRITestData.FileLocation(""), anatomy = :not_a_real_anatomy,
    )
    @test_throws ArgumentError DatasetEntry(;
        source = :ocmr, id = "x", name = "x", location = MRITestData.FileLocation(""), contrast = :not_a_real_contrast,
    )
    @test_throws ArgumentError DatasetEntry(;
        source = :ocmr, id = "x", name = "x", location = MRITestData.FileLocation(""), acquisition_dim = 4,
    )
    @test_throws "but the location says" DatasetEntry(;
        source = :ocmr, id = "x", name = "x", location = MRITestData.FileLocation(""; size = 3), size_bytes = 4,
    )
    @test DatasetEntry(; source = :ocmr, id = "x", name = "x", location = MRITestData.FileLocation("")) isa DatasetEntry
end

@testitem "taxonomy: the documentation has every field" begin
    using MRITestData
    page = read(joinpath(pkgdir(MRITestData), "docs", "src", "taxonomy.md"), String)
    not_imaging = (:source, :id, :size_bytes, :location, :calibration, :extra)
    for field in fieldnames(DatasetEntry)
        field in not_imaging || @test contains(page, "`$(field)`")
    end
end
