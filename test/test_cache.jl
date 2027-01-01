@testitem "cache: layout of the download directory (offline)" begin
    using MRITestData
    using MRITestData: CACHE_DIR, _ismrmrd_path

    mktempdir() do tmp
        old = CACHE_DIR[]
        CACHE_DIR[] = tmp
        try
            e = first(list_datasets(CMRXRECON2024; offline = true))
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

            clear_cache(; source = CMRXRECON2024)
            @test !any(isfile, (path, made, other_version))
            @test isfile(other_source)
            clear_cache()
            @test !isfile(other_source)
            @test isfile(mine)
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

    mktempdir() do tmp
        old = CACHE_DIR[]
        CACHE_DIR[] = joinpath(tmp, "cache")
        try
            function entry_of(file)
                return MRITestData.DatasetEntry(;
                    source = OCMR_SOURCE, id = first(splitext(basename(file))), name = "x",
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

@testitem "download to an explicit path leaves the cache alone (offline)" begin
    using MRITestData
    using MRITestData: CACHE_DIR

    mktempdir() do tmp
        old = CACHE_DIR[]
        CACHE_DIR[] = joinpath(tmp, "cache")
        try
            src = joinpath(tmp, "source.bin")
            write(src, "payload")
            e = MRITestData.DatasetEntry(;
                source = OCMR_SOURCE, id = "nested/file", name = "x",
                location = MRITestData.FileLocation("file://" * src),
            )
            out = download_original(e; path = joinpath(tmp, "out"), progress = false)
            @test read(out, String) == "payload"
            @test !is_cached(e)

            cached = download_original(e; progress = false)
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

@testitem "index: shipped tables are complete (offline)" begin
    using MRITestData
    using MRITestData: CACHE_DIR, ensure_index, _bundled_index_path

    mktempdir() do tmp
        old = CACHE_DIR[]
        CACHE_DIR[] = tmp
        try
            for (source, n) in (OCMR_SOURCE => 377, MRIDATA => 256)
                @test ensure_index(source; offline = true) == _bundled_index_path(source)
                @test index_age_days(source) === nothing
                entries = list_datasets(source; offline = true)
                @test length(entries) >= n
                @test allunique(e.id for e in entries)
                @test all(e -> something(e.approx_size_bytes, 0) > 0, entries)
            end
        finally
            CACHE_DIR[] = old
        end
    end
end

@testitem "index: fetched table replaces the shipped one (offline)" begin
    using MRITestData
    using MRITestData: CACHE_DIR, INDEX_URL, ensure_index, index_path, _bundled_index_path

    mktempdir() do tmp
        old = (CACHE_DIR[], INDEX_URL[])
        CACHE_DIR[] = joinpath(tmp, "cache")
        INDEX_URL[] = "file://" * tmp
        published = joinpath(tmp, basename(_bundled_index_path(OCMR_SOURCE)))
        header = "file name,scn,smp,ech,dur,viw,sli,fov,sub,,slices,size_bytes\n"
        try
            # Nothing is published: the shipped table is used, and the failure is not cached.
            path = @test_logs (:warn, r"shipped with the package") ensure_index(OCMR_SOURCE)
            @test path == _bundled_index_path(OCMR_SOURCE)
            @test index_age_days(OCMR_SOURCE) === nothing

            write(published, header * "fs_9001_3T.h5,30pris,fs,asy,shr,lax,ind,noa,vol,,1,123\n")
            e = only(list_datasets(OCMR_SOURCE))
            @test (e.id, e.approx_size_bytes) == ("fs_9001_3T", 123)
            @test index_age_days(OCMR_SOURCE) < 1

            # An unusable table does not replace the one fetched before.
            write(published, header)
            path = @test_logs (:warn, r"fetched earlier") refresh_index(OCMR_SOURCE)
            @test path == index_path(OCMR_SOURCE)
            @test only(list_datasets(OCMR_SOURCE; offline = true)).id == "fs_9001_3T"
            @test readdir(dirname(path)) == ["ocmr.csv", "ocmr.index_meta.toml"]
        finally
            CACHE_DIR[], INDEX_URL[] = old
        end
    end
end

@testitem "settings: set_refresh_period! round-trip" begin
    using MRITestData

    orig_period = get_refresh_period()
    try
        set_refresh_period!(14)
        @test get_refresh_period() == 14
        @test MRITestData.INDEX_TTL_DAYS[] == 14
        @test_throws ArgumentError set_refresh_period!(-1)
    finally
        set_refresh_period!(orig_period)
    end
end

@testitem "refresh_index no-arg returns one path per source (offline)" begin
    using MRITestData
    using MRITestData: CACHE_DIR, INDEX_URL

    mktempdir() do tmp
        old = (CACHE_DIR[], INDEX_URL[])
        CACHE_DIR[] = tmp
        INDEX_URL[] = "file://" * joinpath(tmp, "missing")
        try
            paths = refresh_index()
            @test length(paths) == length(list_sources())
            @test all(isfile, paths)
        finally
            CACHE_DIR[], INDEX_URL[] = old
        end
    end
end
