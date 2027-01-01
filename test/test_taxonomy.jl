@testitem "taxonomy: every entry of every source obeys the controlled vocabularies" begin
    using MRITestData

    # The regression net for the committed maps: a typo in a map value would already fail
    # at parse time (DatasetEntry's inner constructor validates), and this test names it.
    for s in list_sources(), e in list_datasets(s; offline = true)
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
        source = OCMR_SOURCE, id = "x", name = "x", location = MRITestData.FileLocation(""), anatomy = :not_a_real_anatomy,
    )
    @test_throws ArgumentError DatasetEntry(;
        source = OCMR_SOURCE, id = "x", name = "x", location = MRITestData.FileLocation(""), contrast = :not_a_real_contrast,
    )
    @test_throws ArgumentError DatasetEntry(;
        source = OCMR_SOURCE, id = "x", name = "x", location = MRITestData.FileLocation(""), acquisition_dim = 4,
    )
    @test_throws "but the location says" DatasetEntry(;
        source = OCMR_SOURCE, id = "x", name = "x", location = MRITestData.FileLocation(""; size = 3), size_bytes = 4,
    )
    @test DatasetEntry(; source = OCMR_SOURCE, id = "x", name = "x", location = MRITestData.FileLocation("")) isa DatasetEntry
end

@testitem "taxonomy: dicom_tag coverage — every core field is anchored or a documented extension" begin
    using MRITestData

    # Fields that are transport/identity, not imaging metadata, and so are neither DICOM-
    # anchored nor a documented "extension" (that list is only for imaging concepts DICOM
    # could plausibly cover but doesn't).
    non_imaging = Set([:source, :id, :size_bytes, :location, :calibration, :extra])
    for f in fieldnames(DatasetEntry)
        f in non_imaging && continue
        has_tag = dicom_tag(f) !== nothing
        is_extension = haskey(TAXONOMY_EXTENSIONS, f)
        @test has_tag || is_extension
        @test !(has_tag && is_extension)   # never both
    end
end

@testitem "taxonomy: dicom_keyword round-trips through DICOM_ATTRIBUTES" begin
    using MRITestData

    @test dicom_keyword(:field_strength) == "MagneticFieldStrength"
    @test dicom_keyword(:anatomy) == "BodyPartExamined"
    @test dicom_keyword(:receiver_channels) === nothing   # extension, no DICOM tag
    @test dicom_tag(:field_strength) == (0x0018, 0x0087, "MagneticFieldStrength")
end
