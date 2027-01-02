@testitem "catalog (offline)" begin
    using MRITestData

    all_of(f, xs) = all(f, xs)

    @testset "sources" begin
        sources = list_sources()
        @test allunique(s.name for s in sources)
        @test all(s -> startswith(s.terms, "http"), sources)
        @test all(s -> contains(MRITestData.terms_notice(), s.terms), sources)
        @test_throws "the sources are :mridata, :ocmr" find_datasets(source = :nope)
        @test_throws "unknown source :nope" dataset(:nope, "x")
    end

    @testset "mridata catalog + filtering" begin
        all = find_datasets(; source = :mridata, offline = true)
        @test !isempty(all)
        @test all isa Vector{DatasetEntry}
        @test endswith(all[1].location.address, "mridata.org/download/$(all[1].id)")

        knees = find_datasets(; source = :mridata, offline = true, anatomy = :knee)
        @test all_of(e -> e.anatomy === :knee, knees)

        # `missing` means "no filter"; `nothing` is a value, and selects the entries
        # whose vendor the catalog does not record.
        @test length(find_datasets(; source = :mridata, offline = true, vendor = missing)) == length(all)
        unset = find_datasets(; source = :mridata, offline = true, vendor = nothing)
        @test all_of(e -> e.vendor === nothing, unset)
        @test length(unset) == count(e -> e.vendor === nothing, all)
    end

    @testset "ocmr catalog + filtering" begin
        all = find_datasets(; source = :ocmr, offline = true)
        @test !isempty(all)
        @test all_of(e -> e.anatomy === :heart, all)
        @test all_of(e -> startswith(e.location.address, "https://ocmr.s3.amazonaws.com/data/"), all)

        fs = find_datasets(; source = :ocmr, offline = true, fully_sampled = true)
        @test !isempty(fs)
        @test all_of(e -> e.fully_sampled === true, fs)
        # field strength + slices are derived from the file name / CSV
        @test all_of(e -> e.field_strength !== nothing, fs)

        us = find_datasets(; source = :ocmr, offline = true, fully_sampled = false)
        @test all_of(e -> e.fully_sampled === false, us)

        # membership filter
        @test all_of(e -> e.field_strength in (1.5, 3.0), find_datasets(; source = :ocmr, offline = true, field_strength = (1.5, 3.0)))
    end

    @testset "dataset lookup" begin
        e = find_datasets(; source = :mridata, offline = true)[1]
        @test dataset(:mridata, e.id; offline = true) === e
        for s in list_sources()
            @test_throws "has no dataset with the id" dataset(s.name, "not/an/id"; offline = true)
        end
        @test_throws "refresh_catalog" dataset(:ocmr, "fs_9999_3T"; offline = true)
    end
end

@testitem "catalog: table format" begin
    using MRITestData
    using MRITestData: FileLocation, ZIP_MEMBER, TARGZ_MEMBER, REDIRECTING_URL, _read_catalog
    include(joinpath(pkgdir(MRITestData), "scripts", "catalogs", "common.jl"))

    member(offset) = FileLocation("a.zip"; access = REDIRECTING_URL, packing = ZIP_MEMBER, offset, stored_bytes = 5, deflated = true, size = 9)
    entries = [
        DatasetEntry(;
            source = :ocmr, id = "a/1", name = "First", location = member(3), anatomy = :knee,
            field_strength = 0.55, num_slices = 4, matrix_size = (128, 96), fov_mm = (200.0, 180.5),
            fully_sampled = true, sequence = "turbo spin echo", extra = ["key" => "a = b"],
            calibration = FileLocation("b"; packing = TARGZ_MEMBER, offset = 1, stored_bytes = 2, size = 2),
        ),
        DatasetEntry(; source = :ocmr, id = "2", name = "2", location = FileLocation("http://x/2"), size_bytes = 7, anatomy = :knee),
    ]
    table = _catalog_table(entries)
    @test contains(table, "#anatomy\tknee\n")
    back = mktemp() do path, io
        write(io, table)
        close(io)
        _read_catalog(path, :ocmr)
    end
    for (a, b) in zip(entries, back), field in fieldnames(DatasetEntry)
        @test getfield(a, field) == getfield(b, field)
    end

    read_text(text) = mktemp((path, io) -> (write(io, text); close(io); _read_catalog(path, :ocmr)))
    header = "id\tlocation.address\tlocation.access\tlocation.packing\tfrom_the_future\n"
    @test only(read_text(header * "1\tu\tPUBLIC_URL\tWHOLE_FILE\tx\n")).name == "1"
    newer = "id\tlocation.address\tlocation.access\tlocation.packing\tanatomy\n1\tu\tPUBLIC_URL\tWHOLE_FILE\telbow\n"
    @test only(read_text(newer)).anatomy === nothing     # a value that only later versions have
    @test_throws "2 cells instead of 5" read_text(header * "1\tu\n")
    @test_throws "unknown Access" read_text(header * "1\tu\tFTP\tWHOLE_FILE\tx\n")
    @test_throws "no address" read_text(header * "1\t\tPUBLIC_URL\tWHOLE_FILE\tx\n")
    @test_throws "a tab or a line break" _catalog_table([DatasetEntry(; source = :ocmr, id = "1", name = "a\tb", location = member(1))])
end

@testitem "catalog: tables agree with the maps and rules" begin
    using MRITestData
    include(joinpath(pkgdir(MRITestData), "scripts", "build_catalogs.jl"))
    mktempdir() do dir
        build_catalogs(dir)
        for name in readdir(dir)
            @test read(joinpath(dir, name)) == read(joinpath(pkgdir(MRITestData), "data", name))
        end
        @test length(readdir(dir)) == 5
    end
end

@testitem "catalog: mridata.org scans in two and three dimensions" begin
    using MRITestData
    scan(id) = only(filter(e -> startswith(e.id, id), find_datasets(; source = :mridata, offline = true)))
    geometry(e) = (e.acquisition_dim, e.num_slices, e.matrix_size, e.fov_mm, e.slice_thickness_mm)
    # Slices in the third number of the matrix, slices stated separately, partitions in the
    # matrix, and partitions stated as slices.
    @test geometry(scan("0e0b0437")) == (2, 15, (288, 202), (220.0, 220.0), 6.0)
    @test geometry(scan("e3573a0f")) == (2, 31, (768, 672), (280.0, 245.1), 4.5)
    @test geometry(scan("24777e9a")) == (3, 192, (320, 288), (160.0, 160.0), 0.6)
    @test geometry(scan("52c2fd53")) == (3, 256, (320, 320), (160.0, 160.0), 0.6)
    spectroscopy = scan("a133799b")
    @test geometry(spectroscopy) == ntuple(_ -> nothing, 5)
end

@testitem "catalog: static-index sources bypass the fetch/cache layer" begin
    using MRITestData
    using MRITestData: _bundled_catalog_path, ensure_catalog, CACHE_DIR

    mktempdir() do tmp
        old = CACHE_DIR[]
        CACHE_DIR[] = tmp
        try
            for s in (:cmrxrecon2024, :cmrxrecon300, :usc_speech, :m4raw, :fastmri)
                # Even with force=true there is no upstream: the bundled map is returned
                # as-is and nothing is written into the cache.
                @test ensure_catalog(s; force = true) == _bundled_catalog_path(s)
            end
            @test !isdir(joinpath(tmp, "index"))
        finally
            CACHE_DIR[] = old
        end
    end
end

@testitem "catalog: shared CSV cell readers" begin
    using MRITestData
    include(joinpath(pkgdir(MRITestData), "scripts", "catalogs", "common.jl"))

    col = Dict("i" => 1, "f" => 2, "s" => 3, "blank" => 4)
    row = ["7", "3.7", "  hi ", ""]

    @test _csv_cell_int(row, col, "i") === 7
    @test_throws ArgumentError _csv_cell_int(row, col, "f")
    @test _csv_cell_int(row, col, "missing") === nothing
    @test _csv_cell_int(row, col, "blank") === nothing
    @test _csv_cell_float(row, col, "f") === 3.7
    @test _csv_cell_float(row, col, "i") === 7.0
    @test _csv_cell_float(row, col, "blank") === nothing
    @test _csv_cell_float(row, col, "missing") === nothing
    @test _csv_cell_str(row, col, "s") == "hi"
    @test _csv_cell_str(row, col, "missing") == ""
end

@testitem "catalog: location of a ZIP member" begin
    using MRITestData
    include(joinpath(pkgdir(MRITestData), "scripts", "catalogs", "common.jl"))

    keys = ("start_off", "end_off", "lfh_size", "uncompressed_size", "compression", "start_frag", "end_frag")
    col = Dict(k => i for (i, k) in enumerate(keys))
    l = _zip_location(["100", "199", "30", "512", "8", "", ""], col, PUBLIC_URL, "a.zip")
    @test (l.address, l.access, l.packing) == ("a.zip", PUBLIC_URL, ZIP_MEMBER)
    @test (l.offset, l.stored_bytes, l.deflated, l.size) == (130, 70, true, 512)
    @test !_zip_location(["100", "199", "30", "70", "0", "", ""], col, PUBLIC_URL, "a.zip").deflated

    # Archive in parts of 1000 bytes.
    l = _zip_location(["990", "109", "30", "512", "8", "2", "3"], col, SYNAPSE_PARTS, "a"; part_size = 1000)
    @test (l.offset, l.stored_bytes) == (3020, 90)

    # A row without all coordinates is unusable.
    @test _zip_location(["100", "199", "30", "", "8", "", ""], col, PUBLIC_URL, "a.zip") === nothing
    @test_throws "unsupported ZIP compression" _zip_location(["100", "199", "30", "512", "9", "", ""], col, PUBLIC_URL, "a.zip")
end
@testitem "catalog: missing means no filter and nothing means unset" begin
    using MRITestData
    using MRITestData: _filter_hit

    # `_filter_hit` is the one predicate behind both named-field and `extra` filtering.
    @test _filter_hit(:knee, missing)              # no filter
    @test _filter_hit(nothing, missing)
    @test _filter_hit(nothing, nothing)            # nothing matches an unset field
    @test !_filter_hit(:knee, nothing)
    @test _filter_hit(:knee, :knee)
    @test _filter_hit(3.0, (1.5, 3.0))             # collection membership
    @test !_filter_hit(0.55, (1.5, 3.0))
    @test _filter_hit(8, >=(4))                    # predicate
    @test !_filter_hit(nothing, >=(4))             # unknown values are not passed to it
    @test _filter_hit((224, 168), (224, 168))      # one value, not a collection
    @test _filter_hit((224, 168), [(224, 168), (1, 2)])

    # Whole-catalog behaviour: unknown-value selection is expressible, and the two
    # sentinels partition the catalog.
    every = find_datasets(; source = :fastmri, offline = true)
    unset = find_datasets(; source = :fastmri, offline = true, receiver_channels = nothing)
    known = find_datasets(; source = :fastmri, offline = true, receiver_channels = Returns(true))
    @test length(find_datasets(; source = :fastmri, offline = true, receiver_channels = missing)) == length(every)
    @test length(unset) + length(known) == length(every)
    @test all(e -> e.receiver_channels === nothing, unset)
end

@testitem "find_datasets: extra filters and text share the same sentinels" begin
    using MRITestData

    base = find_datasets(; source = :ocmr, offline = true)
    @test !isempty(base)

    # `missing` (the default) and an explicit `missing` text filter are both no-ops.
    @test length(find_datasets(; source = :ocmr, offline = true, text = missing)) == length(base)
    @test length(find_datasets(; source = :ocmr, offline = true, cohort = missing)) == length(base)

    # A key of `extra` that an entry does not have reads as `nothing`.
    with_coil = find_datasets(; source = :mridata, offline = true, coil_name = Returns(true))
    without = find_datasets(; source = :mridata, offline = true, coil_name = nothing)
    @test length(without) == 2
    @test length(with_coil) + length(without) == length(find_datasets(; source = :mridata, offline = true))
end
