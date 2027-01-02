@testitem "taxonomy: every entry of every source obeys the controlled vocabularies" begin
    using MRITestData

    fields = keys(MRITestData._VOCABULARIES)
    for s in list_sources(), e in find_datasets(; source = s.name, offline = true), field in fields
        value = getfield(e, field)
        value === nothing || @test value in allowed_values(field)
    end
    # A vocabulary has no second way to say "unknown".
    @test !any(field -> :unknown in allowed_values(field), fields)
    @test_throws "the fields that have one are :cohort, :split" allowed_values(:vendor)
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
    for field in keys(MRITestData._VOCABULARIES)
        values = join(("`$(repr(value))`" for value in allowed_values(field)), ", ")
        row = replace(page, r" \([^)|]*\)" => "")
        @test contains(row, "| `$(field)` | $(values) |")
    end
end
