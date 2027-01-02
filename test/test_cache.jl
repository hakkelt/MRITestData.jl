@testitem "cache: layout of the download directory (offline)" begin
    using MRITestData
    using MRITestData: CACHE_DIR, _ismrmrd_path

    mktempdir() do tmp
        old = CACHE_DIR[]
        CACHE_DIR[] = tmp
        try
            e = first(find_datasets(; source = :cmrxrecon2024, offline = true))
            path = cache_path(e)
            @test path == joinpath(tmp, "original", "cmrxrecon2024", e.id * ".mat")
            made = _ismrmrd_path(e)
            other_version = joinpath(tmp, "ismrmrd", "v0", "cmrxrecon2024", "x.h5")
            other_source = joinpath(tmp, "original", "ocmr", "x.h5")
            mine = joinpath(tmp, "notes.txt")
            @test !is_cached(e)
            for f in (path, made, other_version, other_source, mine)
                mkpath(dirname(f))
                write(f, "x")
            end
            @test is_cached(e)

            clear_cache(:cmrxrecon2024)
            @test !any(isfile, (path, made, other_version))
            @test isfile(other_source)
            clear_cache(:all)
            @test !isfile(other_source)
            @test isfile(mine)
            @test_throws "unknown source" clear_cache(:nope)

            @testset "one dataset, with a calibration file" begin
                e, other = filter(e -> e.calibration !== nothing, find_datasets(; source = :cmrxrecon300, offline = true))
                main, calibration = MRITestData._original_paths(e)
                made = (_ismrmrd_path(e), joinpath(tmp, "ismrmrd", "v0", "cmrxrecon300", e.id * ".h5"))
                for f in (main, calibration, made..., cache_path(other))
                    mkpath(dirname(f))
                    write(f, "x")
                end
                @test calibration == joinpath(tmp, "original", "cmrxrecon300", e.id * "_calib.mat")
                @test is_cached(e)
                rm(calibration)
                @test !is_cached(e)
                write(calibration, "x")
                clear_cache(e)
                @test !any(isfile, (main, calibration, made...))
                @test isfile(cache_path(other))
            end
        finally
            CACHE_DIR[] = old
        end
    end
end

@testitem "ismrmrd_file: defects are repaired in a copy (offline)" setup = [Fixtures] begin
    using MRITestData
    using MRITestData: CACHE_DIR, _ismrmrd_path, ISMRMRDFile
    using MRIBase: RawAcquisitionData
    const HDF5 = MRITestData.HDF5

    function add_ecg_description(path)
        block = "<waveformInformation><waveformName>ECG</waveformName></waveformInformation>"
        return HDF5.h5open(path, "r+") do h
            xml = read(h["/dataset/xml"])[1]
            HDF5.delete_object(h, "/dataset/xml")
            h["/dataset/xml"] = [replace(xml, "</ismrmrdHeader>" => block * "</ismrmrdHeader>")]
        end
    end
    same_data(a, b) = [p.data for p in a.profiles] == [p.data for p in b.profiles] &&
        [p.traj for p in a.profiles] == [p.traj for p in b.profiles]
    dwell_times(raw) = [p.head.sample_time_us for p in raw.profiles]

    # The first download stores in the settings that the terms were shown.
    withenv("XDG_CONFIG_HOME" => mktempdir()) do
        mktempdir() do tmp
            old = CACHE_DIR[]
            CACHE_DIR[] = joinpath(tmp, "cache")
            try
                function entry_of(file)
                    return MRITestData.DatasetEntry(;
                        source = :ocmr, id = first(splitext(basename(file))), name = "x",
                        location = MRITestData.FileLocation("file://" * file),
                    )
                end

                @testset "no defect: the original is used" begin
                    e = entry_of(write_cartesian_fixture(joinpath(tmp, "good.h5")))
                    @test ismrmrd_file(e; progress = false) == cache_path(e)
                    @test !isfile(_ismrmrd_path(e))
                end

                @testset "description of the ECG waveforms" begin
                    src = write_cartesian_fixture(joinpath(tmp, "ecg.h5"))
                    expected = load_ismrmrd(src)
                    add_ecg_description(src)
                    before = read(src)
                    @test_throws Exception RawAcquisitionData(ISMRMRDFile(src))
                    @test same_data(load_ismrmrd(src), expected)
                    @test load_ismrmrd(src).params == expected.params
                    @test read(src) == before

                    e = entry_of(src)
                    made = ismrmrd_file(e; progress = false)
                    @test made == _ismrmrd_path(e)
                    @test read(cache_path(e)) == before
                    # Any ISMRMRD reader can read the copy.
                    @test same_data(RawAcquisitionData(ISMRMRDFile(made)), expected)

                    # Used again without the original, made again when the original is newer.
                    rm(cache_path(e))
                    @test ismrmrd_file(e; progress = false) == made
                    @test !is_cached(e)
                    ismrmrd_file(e; force = true, progress = false)
                    @test is_cached(e)
                end

                @testset "missing dwell time" begin
                    description = Dict{String, Any}("identifier" => "x", "readTime_ns" => 64, "simplingTime_ns" => 2)
                    src = write_radial_fixture(
                        joinpath(tmp, "dwell.h5"); nsamp = 32, sample_time_us = 0, trajectory_description = description
                    )
                    before = read(src)
                    e = entry_of(src)
                    made = ismrmrd_file(e; progress = false)
                    raw = RawAcquisitionData(ISMRMRDFile(made))
                    @test all(==(2.0f0), dwell_times(raw))
                    @test same_data(raw, RawAcquisitionData(ISMRMRDFile(src)))
                    @test dwell_times(load_ismrmrd(src)) == dwell_times(raw)
                    @test read(src) == read(cache_path(e)) == before
                end
            finally
                CACHE_DIR[] = old
            end
        end
    end
end

@testitem "download_original: directory, cache and terms of use (offline)" begin
    using MRITestData
    using MRITestData: CACHE_DIR

    # The first download stores in the settings that the terms were shown.
    withenv("XDG_CONFIG_HOME" => mktempdir()) do
        mktempdir() do tmp
            old = CACHE_DIR[]
            CACHE_DIR[] = joinpath(tmp, "cache")
            try
                src = joinpath(tmp, "source.bin")
                write(src, "payload")
                e = MRITestData.DatasetEntry(;
                    source = :ocmr, id = "nested/file", name = "x",
                    location = MRITestData.FileLocation("file://" * src),
                )
                download_to(dir) = download_original(e; dir, progress = false)
                terms = (:info, r"First download from OCMR.*https://www.ocmr.info/download/"s)
                out = @test_logs terms download_to(joinpath(tmp, "out"))
                @test read(out, String) == "payload"
                @test !is_cached(e)

                # The terms are shown once.
                cached = @test_logs download_original(e; progress = false)
                @test cached == cache_path(e)
                # An existing file is kept unless `force` is set.
                write(src, "changed")
                @test read(download_original(e; progress = false), String) == "payload"
                @test read(download_original(e; force = true, progress = false), String) == "changed"
            finally
                CACHE_DIR[] = old
            end
        end
    end
end

@testitem "catalog: shipped tables are complete (offline)" begin
    using MRITestData
    using MRITestData: CACHE_DIR, ensure_catalog, _bundled_catalog_path

    mktempdir() do tmp
        old = CACHE_DIR[]
        CACHE_DIR[] = tmp
        try
            for (source, n) in (:ocmr => 377, :mridata => 256)
                @test ensure_catalog(source; offline = true) == _bundled_catalog_path(source)
                @test catalog_age_days(source) === nothing
                entries = find_datasets(; source, offline = true)
                @test length(entries) >= n
                @test allunique(e.id for e in entries)
                @test all(e -> something(e.size_bytes, 0) > 0, entries)
            end
        finally
            CACHE_DIR[] = old
        end
    end
end

@testitem "catalog: fetched table replaces the shipped one (offline)" begin
    using MRITestData
    using MRITestData: CACHE_DIR, CATALOG_URL, ensure_catalog, _fetched_catalog_path, _bundled_catalog_path

    mktempdir() do tmp
        old = (CACHE_DIR[], CATALOG_URL[])
        CACHE_DIR[] = joinpath(tmp, "cache")
        CATALOG_URL[] = "file://" * tmp
        published = joinpath(tmp, basename(_bundled_catalog_path(:ocmr)))
        header = "id\tsize_bytes\tlocation.address\tlocation.access\tlocation.packing\n"
        try
            # Nothing is published: the shipped table is used, and the failure is not cached.
            path = @test_logs (:warn, r"shipped with the package") ensure_catalog(:ocmr)
            @test path == _bundled_catalog_path(:ocmr)
            @test catalog_age_days(:ocmr) === nothing

            # The fetch is not repeated for every search, only on demand.
            write(published, header * "fs_9001_3T\t123\thttps://example.com\tPUBLIC_URL\tWHOLE_FILE\n")
            @test @test_logs(ensure_catalog(:ocmr)) == _bundled_catalog_path(:ocmr)
            refresh_catalog(:ocmr)
            e = only(find_datasets(source = :ocmr))
            @test (e.id, e.size_bytes) == ("fs_9001_3T", 123)
            @test catalog_age_days(:ocmr) < 1

            # A catalog is used for `ttl_days`.
            write(published, header * "fs_9002_3T\t123\thttps://example.com\tPUBLIC_URL\tWHOLE_FILE\n")
            id() = only(find_datasets(; source = :ocmr, offline = true)).id
            ensure_catalog(:ocmr; ttl_days = 1)
            @test id() == "fs_9001_3T"
            ensure_catalog(:ocmr; ttl_days = -1)
            @test id() == "fs_9002_3T"
            write(published, header * "fs_9001_3T\t123\thttps://example.com\tPUBLIC_URL\tWHOLE_FILE\n")
            ensure_catalog(:ocmr; force = true)

            # An unusable table does not replace the one fetched before.
            write(published, header)
            path = @test_logs (:warn, r"fetched earlier") ensure_catalog(:ocmr; force = true)
            @test path == _fetched_catalog_path(:ocmr)
            @test only(find_datasets(; source = :ocmr, offline = true)).id == "fs_9001_3T"
            @test readdir(dirname(path)) == ["ocmr.meta.toml", "ocmr.tsv"]
        finally
            CACHE_DIR[], CATALOG_URL[] = old
        end
    end
end

@testitem "catalog: a read-only download directory (offline)" begin
    using MRITestData
    using MRITestData: CACHE_DIR

    if !Sys.iswindows()
        mktempdir() do tmp
            old = CACHE_DIR[]
            CACHE_DIR[] = tmp
            chmod(tmp, 0o500)
            try
                @test !isempty(find_datasets(source = :ocmr, offline = true))
                @test isempty(readdir(tmp))
            finally
                chmod(tmp, 0o700)
                CACHE_DIR[] = old
            end
        end
    end
end

@testitem "download_original: several writers, size limit, incomplete files (offline)" begin
    using MRITestData
    using MRITestData: CACHE_DIR, DatasetEntry, FileLocation, _fetch_file, _write_file
    using MRITestData.Downloads: Downloads

    withenv("XDG_CONFIG_HOME" => mktempdir()) do
        mktempdir() do tmp
            old = CACHE_DIR[]
            CACHE_DIR[] = joinpath(tmp, "cache")
            try
                dest = joinpath(tmp, "a", "x.h5")
                # Both write at the same time, and each has a file of its own.
                _write_file(dest) do first_part
                    write(first_part, "first")
                    _write_file(second_part -> write(second_part, "second"), dest)
                    @test read(dest, String) == "second"
                end
                @test read(dest, String) == "first"
                @test_throws "stop" _write_file(part -> (write(part, "x"); error("stop")), dest)
                @test readdir(dirname(dest)) == ["x.h5"]
                @test read(dest, String) == "first"

                main, calibration = joinpath(tmp, "main"), joinpath(tmp, "calibration")
                write(main, "12345")
                write(calibration, "123")
                file(path) = FileLocation("file://" * path; size = filesize(path))
                e = DatasetEntry(; source = :ocmr, id = "x", name = "x", location = file(main), calibration = file(calibration))
                @test_throws "8 bytes to download" download_original(e; max_bytes = 7, progress = false)
                @test !ispath(joinpath(tmp, "cache", "original"))
                path = download_original(e; max_bytes = 8, progress = false)
                @test is_cached(e) && read(MRITestData._calibration_path(path), String) == "123"
                @test download_original(e; max_bytes = 0) == path

                left_behind = path * ".jl_123.part"
                write(left_behind, "x")
                clear_cache(e)
                @test !isfile(left_behind) && !is_cached(e)
            finally
                CACHE_DIR[] = old
            end
        end
    end
end

@testitem "settings: stored for the user, environment variables first" begin
    using MRITestData
    using MRITestData: CACHE_DIR, set_download_path!, set_synapse_token!, _init_download_path, _settings_path, _synapse_token

    old = CACHE_DIR[]
    mktempdir() do dir
        no_variables = ("SYNAPSE_AUTH_TOKEN" => nothing, "MRITESTDATA_DOWNLOAD_PATH" => nothing)
        try
            withenv("XDG_CONFIG_HOME" => dir, no_variables...) do
                @test _synapse_token() == ""
                set_synapse_token!("stored")
                @test _synapse_token() == "stored"
                @test startswith(_settings_path(), dir)
                Sys.iswindows() || @test filemode(_settings_path()) & 0o077 == 0
                @test withenv(_synapse_token, "SYNAPSE_AUTH_TOKEN" => "variable") == "variable"
                private = first(find_datasets(source = :cmrxrecon2024, offline = true))
                @test !MRITestData.lacks_synapse_token(private)
                @test_throws ArgumentError set_synapse_token!("")
                set_synapse_token!(nothing)
                @test MRITestData.lacks_synapse_token(private)
                @test !MRITestData.lacks_synapse_token(first(find_datasets(source = :ocmr, offline = true)))
                set_synapse_token!("stored")

                downloads = joinpath(dir, "downloads")
                set_download_path!(downloads)
                @test isdir(downloads)
                @test _synapse_token() == "stored"
                CACHE_DIR[] = ""
                _init_download_path()
                @test CACHE_DIR[] == downloads
                withenv(_init_download_path, "MRITESTDATA_DOWNLOAD_PATH" => "cache")
                @test CACHE_DIR[] == MRITestData._SCRATCH_DIR[]

                set_download_path!(nothing)
                _init_download_path()
                @test CACHE_DIR[] == ""
                e = first(find_datasets(source = :ocmr, offline = true))
                @test_throws "No download path" download_original(e)
                @test_throws ArgumentError set_download_path!(:elsewhere)
                @test_throws ArgumentError set_download_path!("")
            end
        finally
            CACHE_DIR[] = old
        end
    end
end

@testitem "refresh_catalog: a failed fetch keeps the shipped catalogs (offline)" begin
    using MRITestData
    using MRITestData: CACHE_DIR, CATALOG_URL

    mktempdir() do tmp
        old = (CACHE_DIR[], CATALOG_URL[])
        CACHE_DIR[] = tmp
        CATALOG_URL[] = "file://" * joinpath(tmp, "missing")
        try
            @test_logs (:warn, r"shipped with") (:warn, r"shipped with") @test refresh_catalog() === nothing
            @test catalog_age_days(:ocmr) === nothing
            @test_throws "unknown source" catalog_age_days(:nope)
            @test_throws "unknown source" refresh_catalog(:nope)
        finally
            CACHE_DIR[], CATALOG_URL[] = old
        end
    end
end
