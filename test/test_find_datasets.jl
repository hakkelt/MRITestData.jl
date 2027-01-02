@testitem "find_datasets (offline)" begin
    using MRITestData

    all_of(f, xs) = all(f, xs)

    @testset "across all sources" begin
        both = find_datasets(; offline = true)
        @test both isa Vector{DatasetEntry}
        # union of every per-source catalog
        n = sum(s -> length(find_datasets(; source = s.name, offline = true)), list_sources())
        @test length(both) == n
        @test any(e -> e.source === :mridata, both)
        @test any(e -> e.source === :ocmr, both)
        @test any(e -> e.source === :cmrxrecon2024, both)
    end

    @testset "single source argument" begin
        only_ocmr = find_datasets(; source = :ocmr, offline = true)
        @test !isempty(only_ocmr)
        @test all_of(e -> e.source === :ocmr, only_ocmr)
        two = find_datasets(; source = (:ocmr, :m4raw), offline = true)
        @test Set(e.source for e in two) == Set([:ocmr, :m4raw])
    end

    @testset "field filters" begin
        knees = find_datasets(; source = :mridata, anatomy = :knee, offline = true)
        @test all_of(e -> e.anatomy === :knee, knees)

        fs = find_datasets(; source = :ocmr, fully_sampled = true, offline = true)
        @test !isempty(fs)
        @test all_of(e -> e.fully_sampled === true, fs)

        # predicate + membership
        strong = find_datasets(; field_strength = f -> f !== nothing && f >= 3.0, offline = true)
        @test all_of(e -> e.field_strength >= 3.0, strong)
        mem = find_datasets(; source = :ocmr, field_strength = (1.5, 3.0), offline = true)
        @test all_of(e -> e.field_strength in (1.5, 3.0), mem)
    end

    @testset "values that cannot match are errors" begin
        mridata(; filters...) = find_datasets(; source = :mridata, offline = true, filters...)
        two = mridata(contrasts = 2)
        @test !isempty(two) && all(e -> e.extra["contrasts"] === 2, two)
        @test length(mridata(contrasts = >=(2))) >= length(two)
        @test_throws "the values are numbers" mridata(contrasts = "2")
        @test_throws "the values are numbers" mridata(contrasts = (1, "2"))
        @test_throws "the values are strings" find_datasets(source = :ocmr, slice_mode = :stack, offline = true)
        @test_throws ":siemens" find_datasets(vendor = :Siemens, offline = true)
        # The vendor exists, only not in this source.
        @test isempty(find_datasets(source = :ocmr, vendor = :ge, offline = true))
    end

    @testset "text and regular expressions" begin
        prisma = find_datasets(text = "prisma", offline = true)
        @test !isempty(prisma)
        @test prisma == find_datasets(text = r"prisma"i, offline = true)
        @test Set(prisma) ⊇ Set(find_datasets(scanner_model = r"Prisma", offline = true)) != Set()
        @test !isempty(find_datasets(source = :mridata, coil_name = r"Knee", offline = true))
        @test_throws "wrong type" find_datasets(num_slices = r"1", offline = true)
    end

    @testset "extra-field filters" begin
        # OCMR decodes cohort (volunteer/patient) as a core field, not `extra`.
        withcohort = filter(e -> e.cohort !== nothing, find_datasets(; source = :ocmr, offline = true))
        if !isempty(withcohort)
            want = withcohort[1].cohort
            res = find_datasets(; source = :ocmr, cohort = want, offline = true)
            @test !isempty(res)
            @test all_of(e -> e.cohort == want, res)
        end
        withmodel = filter(e -> haskey(e.extra, "slice_mode"), find_datasets(; source = :ocmr, offline = true))
        if !isempty(withmodel)
            want = withmodel[1].extra["slice_mode"]
            res = find_datasets(; source = :ocmr, slice_mode = want, offline = true)
            @test !isempty(res)
            @test all_of(e -> get(e.extra, "slice_mode", nothing) == want, res)
        end
    end

    @testset "free-text search" begin
        # every OCMR entry's name contains "OCMR"
        @test !isempty(find_datasets(; source = :ocmr, text = "ocmr", offline = true))
        # case-insensitive, and a nonsense needle matches nothing
        @test isempty(find_datasets(; text = "definitely-not-a-dataset-zzz", offline = true))
        # regex needle
        @test !isempty(find_datasets(; source = :ocmr, text = r"OCMR"i, offline = true))
    end
end

@testitem "find_datasets: filters that can never match are errors" begin
    using MRITestData
    q(; filters...) = find_datasets(; offline = true, filters...)

    @test_throws "has the name anatomi" q(anatomi = :knee)
    @test_throws "has the name slice_mode" q(source = :fastmri, slice_mode = "stack")
    @test_throws "anatomy = :kne is not one of (:heart" q(anatomy = :kne)
    @test_throws "anatomy = :kne is not one of" q(anatomy = (:knee, :kne))
    @test_throws "is not one of" q(anatomy = "knee")
    @test_throws "has the wrong type" q(field_strength = "3T")
    @test_throws "has the wrong type" q(fully_sampled = 1)
    @test_throws "has the wrong type" q(vendor = "siemens")

    @test !isempty(q(field_strength = 3))
    @test !isempty(q(num_slices = 10:20))
    @test !isempty(q(matrix_size = (320, 288)))
    @test !isempty(q(fov_mm = (200, 200)))
    @test !isempty(q(id = "fs_0001_1_5T"))
end

@testitem "find_datasets: the result is a table" begin
    using MRITestData
    using DataFrames: DataFrame, nrow
    entries = find_datasets(source = :ocmr, offline = true)
    df = DataFrame(entries)
    @test nrow(df) == length(entries)
    @test df.field_strength == [e.field_strength for e in entries]
end
