@testitem "cache (offline)" begin
    using MRITestData
    using MRITestData: CACHE_DIR, cache_path, _write_meta, _sha256_hex

    mktempdir() do tmp
        old = CACHE_DIR[]
        CACHE_DIR[] = tmp
        try
            e = list_datasets(OCMR_SOURCE; offline = true)[1]

            @test !is_cached(e)
            path = cache_path(e)
            @test startswith(path, tmp)
            @test endswith(path, ".h5")

            # Fake a completed download: write a file + matching sidecar.
            mkpath(dirname(path))
            write(path, b"not really hdf5 but enough for cache bookkeeping")
            digest = _sha256_hex(path)
            _write_meta(e, path, digest)

            @test is_cached(e)               # no pinned sha256 -> existence suffices

            # Pinned-but-mismatched checksum must invalidate the cache.
            e_bad = MRITestData.DatasetEntry(;
                source = e.source, id = e.id,
                name = e.name, url = e.url, sha256 = "deadbeef"
            )
            @test !is_cached(e_bad)

            # Pinned-and-matching checksum is cached.
            e_ok = MRITestData.DatasetEntry(;
                source = e.source, id = e.id,
                name = e.name, url = e.url, sha256 = digest
            )
            @test is_cached(e_ok)

            # clear_cache removes it.
            clear_cache(; source = OCMR_SOURCE)
            @test !is_cached(e)
        finally
            CACHE_DIR[] = old
        end
    end
end

@testitem "cached file stays valid after load_raw patches it (offline)" setup = [Fixtures] begin
    using MRITestData
    using MRITestData: CACHE_DIR, cache_path, _read_meta, _write_meta, _sha256_hex
    const HDF5 = MRITestData.HDF5

    mktempdir() do tmp
        old = CACHE_DIR[]
        CACHE_DIR[] = tmp
        try
            e = first(list_datasets(OCMR_SOURCE; offline = true))
            path = cache_path(e)
            mkpath(dirname(path))
            Fixtures.write_cartesian_fixture(path)
            block = "<waveformInformation><waveformName>ECG</waveformName></waveformInformation>"
            HDF5.h5open(path, "r+") do h
                xml = read(h["/dataset/xml"])[1]
                HDF5.delete_object(h, "/dataset/xml")
                h["/dataset/xml"] = [replace(xml, "</ismrmrdHeader>" => block * "</ismrmrdHeader>")]
            end
            digest = _sha256_hex(path)
            _write_meta(e, path, digest)
            @test is_cached(e)
            @test !isempty(load_raw(e).profiles)
            @test _sha256_hex(path) != digest        # patched in place
            @test is_cached(e)
            @test _read_meta(e)["sha256"] == digest

            # A file changed by something else is not made valid by the patch.
            HDF5.h5open(path, "r+") do h
                xml = read(h["/dataset/xml"])[1]
                HDF5.delete_object(h, "/dataset/xml")
                h["/dataset/xml"] = [replace(xml, "</ismrmrdHeader>" => block * "</ismrmrdHeader>")]
            end
            @test !is_cached(e)
            load_raw(path)
            @test !is_cached(e)
        finally
            CACHE_DIR[] = old
        end
    end
end

@testitem "download to an explicit path leaves the cache alone (offline)" begin
    using MRITestData
    using MRITestData: CACHE_DIR, cache_path, _meta_path

    mktempdir() do tmp
        old = CACHE_DIR[]
        CACHE_DIR[] = joinpath(tmp, "cache")
        try
            src = joinpath(tmp, "source.bin")
            write(src, "payload")
            e = MRITestData.DatasetEntry(;
                source = OCMR_SOURCE, id = "nested/file", name = "x", url = "file://" * src,
            )
            out = download_dataset(e; path = joinpath(tmp, "out"), progress = false)
            @test read(out, String) == "payload"
            @test !isfile(_meta_path(e))
            @test !is_cached(e)

            cached = download_dataset(e; progress = false)
            @test cached == cache_path(e)
            sidecar = read(_meta_path(e), String)
            download_dataset(e; path = joinpath(tmp, "out"), force = true, progress = false)
            @test read(_meta_path(e), String) == sidecar
        finally
            CACHE_DIR[] = old
        end
    end
end

@testitem "index cache fallback (offline)" begin
    using MRITestData
    using MRITestData: CACHE_DIR, index_path, ensure_index

    mktempdir() do tmp
        old = CACHE_DIR[]
        CACHE_DIR[] = tmp
        try
            # No cached index yet -> age is nothing, offline list still works via the
            # bundled fallback files.
            @test index_age_days(OCMR_SOURCE) === nothing
            @test !isempty(list_datasets(OCMR_SOURCE; offline = true))
            @test !isempty(list_datasets(MRIDATA; offline = true))

            # ensure_index(offline) returns a usable path without touching the network.
            p = ensure_index(OCMR_SOURCE; offline = true)
            @test isfile(p)
        finally
            CACHE_DIR[] = old
        end
    end
end

@testitem "fetch_sizes preserves already-sized entries and returns correct shape" begin
    using MRITestData

    entries = list_datasets(MRIDATA; offline = true)
    @test !isempty(entries)

    # Entries without approx_size_bytes stay as-is (no network call for them here —
    # we just verify the function returns a Vector{DatasetEntry} of the same length
    # with no error, and that entries already carrying a size are unchanged).
    pre_sized = filter(e -> e.approx_size_bytes !== nothing, entries)
    # Run with all entries but block network by picking entries that already have size
    # (or none at all — the function is safe to call offline, it just returns nothing for unknowns).
    result = fetch_sizes(pre_sized)
    @test result isa Vector{DatasetEntry}
    @test length(result) == length(pre_sized)
    for (orig, got) in zip(pre_sized, result)
        @test got.approx_size_bytes === orig.approx_size_bytes
        @test got.id == orig.id
    end
end

@testitem "PARALLEL_CHUNKS and PARALLEL_MIN_BYTES are configurable" begin
    using MRITestData

    old_chunks = MRITestData.PARALLEL_CHUNKS[]
    old_min = MRITestData.PARALLEL_MIN_BYTES[]
    try
        MRITestData.PARALLEL_CHUNKS[] = 1
        @test MRITestData.PARALLEL_CHUNKS[] == 1
        MRITestData.PARALLEL_MIN_BYTES[] = 1024
        @test MRITestData.PARALLEL_MIN_BYTES[] == 1024
    finally
        MRITestData.PARALLEL_CHUNKS[] = old_chunks
        MRITestData.PARALLEL_MIN_BYTES[] = old_min
    end
end

@testitem "settings: set_chunk_size! / set_min_file_size! / set_refresh_period! round-trip" begin
    using MRITestData

    # Save originals so we can restore them after the test.
    orig_chunks = get_chunk_size()
    orig_min = get_min_file_size()
    orig_period = get_refresh_period()
    try
        set_chunk_size!(2)
        @test get_chunk_size() == 2
        @test MRITestData.PARALLEL_CHUNKS[] == 2

        set_min_file_size!(1024)
        @test get_min_file_size() == 1024
        @test MRITestData.PARALLEL_MIN_BYTES[] == 1024

        set_refresh_period!(14)
        @test get_refresh_period() == 14
        @test MRITestData.INDEX_TTL_DAYS[] == 14

        @test_throws ArgumentError set_chunk_size!(0)
        @test_throws ArgumentError set_min_file_size!(-1)
        @test_throws ArgumentError set_refresh_period!(-1)
    finally
        set_chunk_size!(orig_chunks)
        set_min_file_size!(orig_min)
        set_refresh_period!(orig_period)
    end
end

@testitem "copy_dataset copies a cached file to a custom destination" begin
    using MRITestData
    using MRITestData: CACHE_DIR, _write_meta, _sha256_hex

    mktempdir() do tmp
        old = CACHE_DIR[]
        CACHE_DIR[] = tmp
        try
            e = list_datasets(OCMR_SOURCE; offline = true)[1]
            path = cache_path(e)

            # Fake a completed download.
            mkpath(dirname(path))
            write(path, b"fake dataset content for copy test")
            digest = _sha256_hex(path)
            _write_meta(e, path, digest)

            dest = joinpath(tmp, "copy_dest.h5")
            result = copy_dataset(e; dest = dest, progress = false)
            @test result == dest
            @test isfile(dest)
            @test read(dest) == read(path)
        finally
            CACHE_DIR[] = old
        end
    end
end

@testitem "is_cached uses mtime when no sha256 is pinned" begin
    using MRITestData
    using MRITestData: CACHE_DIR, _write_meta, _sha256_hex

    mktempdir() do tmp
        old = CACHE_DIR[]
        CACHE_DIR[] = tmp
        try
            e = list_datasets(OCMR_SOURCE; offline = true)[1]
            path = cache_path(e)
            mkpath(dirname(path))
            write(path, b"initial content")
            digest = _sha256_hex(path)
            _write_meta(e, path, digest)

            @test is_cached(e)

            # Modify the file — mtime changes, cache should be invalidated.
            sleep(0.01)   # ensure mtime differs (filesystem resolution)
            write(path, b"modified content")
            @test !is_cached(e)
        finally
            CACHE_DIR[] = old
        end
    end
end

@testitem "refresh_index no-arg returns one path per source" begin
    using MRITestData
    using MRITestData: CACHE_DIR

    # The no-arg refresh_index must return a collection with one entry per source.
    # We don't actually hit the network here — we only verify the shape of the return
    # value, which is independent of whether the fetches succeed or fail (failures fall
    # back to the bundled index and return a valid path).
    mktempdir() do tmp
        old = CACHE_DIR[]
        CACHE_DIR[] = tmp
        try
            paths = refresh_index(; progress = false)
            @test paths isa AbstractVector
            @test length(paths) == length(list_sources())
            @test all(isfile, paths)
        finally
            CACHE_DIR[] = old
        end
    end
end

@testitem "clear_cache leaves files of the user alone (offline)" begin
    using MRITestData
    using MRITestData: CACHE_DIR, cache_path, _write_meta, _converted_path

    mktempdir() do tmp
        old = CACHE_DIR[]
        CACHE_DIR[] = tmp
        try
            e = first(list_datasets(M4RAW; offline = true))
            path = cache_path(e)
            mkpath(dirname(path))
            write(path, "download")
            _write_meta(e, path, "")
            own = [path, path * ".meta.toml", _converted_path(e), first(splitext(path)) * "__mrd.h5", path * ".part"]
            foreach(f -> isfile(f) || write(f, "x"), own)
            user = [joinpath(tmp, "m4raw", "notes.txt"), joinpath(dirname(path), "my_recon.h5")]
            foreach(f -> write(f, "mine"), user)

            clear_cache(; source = M4RAW)
            @test !any(isfile, own)
            @test all(isfile, user)

            foreach(rm, user)
            clear_cache()
            @test !isdir(joinpath(tmp, "m4raw"))
        finally
            CACHE_DIR[] = old
        end
    end
end
