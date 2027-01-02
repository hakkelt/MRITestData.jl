@testitem "batch: many datasets, failures, shared folders, offline mode (offline)" setup = [] begin
    using MRITestData
    using MRITestData: CACHE_DIR, SHARED_DIRS, BatchError, DatasetEntry, FileLocation, ZIP_MEMBER, set_shared_paths!

    old = (CACHE_DIR[], SHARED_DIRS[])
    mktempdir() do tmp
        withenv("XDG_CONFIG_HOME" => joinpath(tmp, "config"), "MRITESTDATA_OFFLINE" => nothing) do
            CACHE_DIR[] = joinpath(tmp, "cache")
            SHARED_DIRS[] = String[]
            source(i) = joinpath(tmp, "source$(i)")
            function entry(i; size = 10)
                return DatasetEntry(;
                    source = :ocmr, id = "scan$(i)", name = "scan$(i)", size_bytes = size,
                    location = FileLocation("file://" * source(i)),
                )
            end
            foreach(i -> write(source(i), fill(UInt8(i), 10)), 1:9)
            entries = entry.(1:9)
            try
                paths = download_original(entries; progress = false)
                @test paths == cache_path.(entries)
                @test all(i -> read(paths[i]) == fill(UInt8(i), 10), 1:9)
                @test isempty(download_original(DatasetEntry[]))

                # The others are finished, and a repeated call works on the one that failed.
                foreach(clear_cache, entries)
                rm(source(4))
                err = try
                    download_original(entries; progress = false)
                catch err
                    err
                end
                @test err isa BatchError && first.(err.failed) == [entries[4]] && isempty(err.not_tried)
                @test occursin("1 of 9 datasets failed", sprint(showerror, err)) && occursin("ocmr:scan4", sprint(showerror, err))
                @test count(is_cached, entries) == 8
                write(source(4), fill(0x04, 10))
                @test download_original(entries; progress = false) == paths

                # Giving up early, and limits for the sum.
                missing_files = entry.(11:30)
                err = try
                    download_original(missing_files; progress = false, ntasks = 1)
                catch err
                    err
                end
                @test length(err.failed) == 5 && length(err.not_tried) == 15
                foreach(clear_cache, entries)
                @test_throws "90 bytes to download" download_original(entries; max_bytes = 89)
                @test_throws "ntasks" download_original(entries; ntasks = 0)
                @test_throws "free at" download_original(entry(1; size = 10^18))
                @test_logs (:warn, r"11 according to the catalog") match_mode = :any download_original(entry(1; size = 11); progress = false)

                # A shared folder is read and not changed.
                lab = joinpath(tmp, "lab")
                CACHE_DIR[] = lab
                download_original(entries[1:2]; progress = false)
                lab_file = cache_path(entries[2])
                CACHE_DIR[] = joinpath(tmp, "mine")
                @test !is_cached(entries[2])
                set_shared_paths!(lab)
                @test is_cached(entries[2])
                @test download_original(entries[2]) == lab_file
                clear_cache(entries[2])
                clear_cache(:all)
                @test isfile(lab_file) && !ispath(CACHE_DIR[])
                mkpath(joinpath(CACHE_DIR[], "original"))
                if !Sys.iswindows()
                    symlink(joinpath(lab, "original", "ocmr"), joinpath(CACHE_DIR[], "original", "ocmr"))
                    clear_cache(entries[2])
                    clear_cache(:ocmr)
                    @test isfile(lab_file)
                end
                SHARED_DIRS[] = String[]
                MRITestData._init_download_path()
                @test SHARED_DIRS[] == [lab]
                withenv(MRITestData._init_download_path, "MRITESTDATA_SHARED_PATH" => tmp)
                @test SHARED_DIRS[] == [tmp]
                set_shared_paths!()
                @test isempty(SHARED_DIRS[])
                @test_throws "no directory" set_shared_paths!(joinpath(tmp, "nope"))

                withenv("MRITESTDATA_OFFLINE" => "true") do
                    CACHE_DIR[] = lab
                    @test download_original(entries[2]) == lab_file
                    @test_throws "ocmr:scan3 is not on disk" download_original(entries[3])
                    @test_throws "and 1 more are not on disk" ismrmrd_file(entries[1:4])
                    @test !isempty(find_datasets(source = :ocmr))
                end

                # `dir` is a place of its own.
                there = download_original(entries[5]; dir = joinpath(tmp, "there"), progress = false)
                @test there == joinpath(tmp, "there", "scan5.h5") && !is_cached(entries[5])
            finally
                CACHE_DIR[], SHARED_DIRS[] = old
            end
        end
    end
end

@testitem "archives and selections (offline)" begin
    using MRITestData
    using MRITestData: DatasetEntry, _archive_name

    archives = list_archives(source = :fastmri, anatomy = :knee, offline = true)
    name = "knee_multicoil_val.tar.xz"
    a = only(filter(a -> a.archive == name, archives))
    members = find_datasets(archive = name, offline = true)
    @test length(members) == a.datasets > 100 && sum(e -> e.size_bytes, members) == a.size_bytes
    @test all(e -> e.split === :val && e.anatomy === :knee, members)
    @test sum(a -> a.datasets, list_archives(source = :fastmri, offline = true)) == length(find_datasets(source = :fastmri, offline = true))
    @test isempty(list_archives(source = :ocmr, offline = true))
    @test "M4RawV1.5_multicoil_val.zip" in [a.archive for a in list_archives(source = :m4raw, offline = true)]
    @test !isempty(find_datasets(archive = r"^knee_multicoil", offline = true))
    @test isempty(find_datasets(source = :ocmr, archive = name, offline = true))
    @test_throws "no archive" find_datasets(archive = "nope.zip", offline = true)
    @test_throws "did you mean `anatomy`" find_datasets(anatomi = :knee, offline = true)

    entries = find_datasets(offline = true)
    selection = reverse([entries[1:97:end]; only(find_datasets(source = :ocmr, text = "fs_0001_1_5T", offline = true))])
    mktempdir() do dir
        path = joinpath(dir, "paper.tsv")
        save_selection(path, selection)
        back = load_selection(path)
        @test length(back) == length(selection)
        for (a, b) in zip(selection, back), field in fieldnames(DatasetEntry)
            @test getfield(a, field) == getfield(b, field)
        end
        @test_throws "has no column" load_selection(joinpath(pkgdir(MRITestData), "data", "ocmr.tsv"))
    end
end
