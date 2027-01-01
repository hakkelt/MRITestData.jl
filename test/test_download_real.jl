# Opt-in real-download tests (tag :network). Skipped unless the runner includes the
# :network tag (see runtests.jl, gated by MRITESTDATA_NETWORK_TESTS=true). These hit
# OCMR / mridata.org live, refresh the index, download a relatively-small dataset,
# and load it into a RawAcquisitionData.

@testitem "OCMR: refresh index + download + load" tags = [:network] begin
    using MRITestData

    mktempdir() do tmp
        old = MRITestData.CACHE_DIR[]
        MRITestData.CACHE_DIR[] = tmp
        try
            # Fetch the published OCMR index, then pick the relatively-smallest
            # candidate: a fully-sampled, single-slice file. Try candidates in order
            # until one loads without error (some files have non-standard XML headers
            # that MRIFiles cannot parse).
            refresh_index(OCMR_SOURCE)
            @test index_age_days(OCMR_SOURCE) !== nothing

            candidates = filter(
                e -> e.fully_sampled === true && e.num_slices == 1,
                list_datasets(OCMR_SOURCE),
            )
            @test !isempty(candidates)

            raw = nothing
            chosen = nothing
            for e in candidates
                path = download_original(e; progress = false)
                @test isfile(path)
                @test filesize(path) > 0
                @test is_cached(e)
                @test download_original(e; progress = false) == path   # cached, same path
                try
                    raw = load_ismrmrd(path)
                    chosen = e
                    break
                catch err
                    @warn "Skipping $(e.name): $(sprint(showerror, err))"
                end
            end
            @test chosen !== nothing  # at least one candidate loaded successfully
            @test raw !== nothing
            @test !isempty(raw.profiles)
        finally
            MRITestData.CACHE_DIR[] = old
        end
    end
end

@testitem "mridata: download + load (smallest 2D entry)" tags = [:network] begin
    using MRITestData

    mktempdir() do tmp
        old = MRITestData.CACHE_DIR[]
        MRITestData.CACHE_DIR[] = tmp
        try
            # Smallest files first, 2D before 3D. Retry downloads on timeout (mridata.org is
            # sometimes unstable) and skip on any recon failure.
            entries = list_datasets(MRIDATA)
            @test !isempty(entries)

            entries_2d = filter(
                e -> e.approx_size_bytes !== nothing && e.acquisition_dim == 2,
                entries,
            )
            entries_3d = filter(
                e -> e.approx_size_bytes !== nothing && e.acquisition_dim == 3,
                entries,
            )
            # Try 2D first, then 3D, both sorted smallest-first.
            candidates = vcat(
                sort(entries_2d; by = e -> e.approx_size_bytes),
                sort(entries_3d; by = e -> e.approx_size_bytes),
            )
            @test !isempty(candidates)

            raw = nothing
            chosen = nothing
            for e in candidates
                path = try
                    download_original(e; progress = false)
                catch err
                    msg = sprint(showerror, err)
                    if occursin("timed out", msg)
                        @warn "mridata.org timed out downloading $(e.id); retrying in 10 s"
                        sleep(10)
                        try
                            download_original(e; progress = false)
                        catch err2
                            if occursin("timed out", sprint(showerror, err2))
                                @warn "mridata.org still unreachable; skipping download test"
                                return
                            end
                            rethrow(err2)
                        end
                    else
                        rethrow(err)
                    end
                end
                @test isfile(path)
                @test filesize(path) > 0
                try
                    raw = load_ismrmrd(path)
                    chosen = e
                    break
                catch err
                    @warn "Skipping $(e.id): $(sprint(showerror, err))"
                end
            end
            @test chosen !== nothing
            @test raw !== nothing
            @test !isempty(raw.profiles)
        finally
            MRITestData.CACHE_DIR[] = old
        end
    end
end

@testitem "OCMR: whole file by parallel requests" tags = [:network] begin
    using MRITestData
    import Downloads
    using MRITestData: ArchiveReader, FileLocation, _copy_range, _probe_url, _read_range

    url = "https://ocmr.s3.amazonaws.com/data/fs_0001_1_5T.h5"
    ranges, total = _probe_url(url)
    @test ranges && total > 20 * 1024^2

    # More than one request, compared with a single request for the same bytes.
    reader = ArchiveReader(FileLocation(url))
    nbytes = 2 * MRITestData._BLOCK_BYTES + 1_000
    io = IOBuffer()
    _copy_range(io, (first_byte, last_byte) -> _read_range(reader, first_byte, last_byte), 0, nbytes)
    single = IOBuffer()
    Downloads.download(url, single; headers = ["Range" => "bytes=0-$(nbytes - 1)"])
    @test take!(io) == take!(single)
end
