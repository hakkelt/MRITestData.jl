@testitem "range download retries transient HTTP failures (offline)" begin
    using MRITestData
    using MRITestData: _download_range_retrying, _download_range_resolving, Downloads

    http_error(status) = Downloads.RequestError(
        "https://example.invalid/x", 0, "HTTP/1.1 $status",
        Downloads.Response("https", "https://example.invalid/x", status, "HTTP/1.1 $status", Pair{String, String}[]),
    )

    # A stand-in for `_download_range` that fails `nfail` times with `status`, then returns
    # the requested span; it records the URL of every call.
    function flaky(nfail, status)
        urls = String[]
        f = function (url, so, eo; on_progress = nothing)
            push!(urls, url)
            length(urls) <= nfail && throw(http_error(status))
            return UInt8.(so:eo)
        end
        return f, urls
    end

    @testset "fails twice with 403, then succeeds" begin
        fetch, urls = flaky(2, 403)
        resolves = Ref(0)
        resolve = () -> (resolves[] += 1; "https://example.invalid/fresh$(resolves[])")
        delays = Float64[]
        bytes = _download_range_retrying(
            "https://example.invalid/first", resolve, 3, 7;
            fetch = fetch, pause = d -> push!(delays, d), backoff = 0.5,
        )
        @test bytes == UInt8.(3:7)
        @test length(urls) == 3
        @test delays == [0.5, 1.0]                 # exponential backoff
        @test resolves[] == 1                      # re-presigned after two failures
        @test urls == ["https://example.invalid/first", "https://example.invalid/first", "https://example.invalid/fresh1"]
    end

    @testset "5xx is retried" begin
        fetch, urls = flaky(1, 503)
        bytes = _download_range_retrying("u", () -> "v", 0, 1; fetch = fetch, pause = _ -> nothing)
        @test bytes == UInt8[0, 1]
        @test length(urls) == 2
    end

    @testset "fails every time: gives up after `attempts` and rethrows the HTTP error" begin
        fetch, urls = flaky(typemax(Int), 403)
        resolves = Ref(0)
        err = try
            _download_range_retrying(
                "u", () -> (resolves[] += 1; "v"), 0, 1;
                fetch = fetch, pause = _ -> nothing, attempts = 5,
            )
            nothing
        catch e
            e
        end
        @test err isa Downloads.RequestError
        @test err.response.status == 403
        @test length(urls) == 5
        @test resolves[] == 2                      # after failures 2 and 4
    end

    @testset "other errors are not retried" begin
        fetch, urls = flaky(typemax(Int), 404)
        @test_throws Downloads.RequestError _download_range_retrying(
            "u", () -> "v", 0, 1; fetch = fetch, pause = _ -> error("must not wait"),
        )
        @test length(urls) == 1
        calls = Ref(0)
        boom = (url, so, eo; on_progress = nothing) -> (calls[] += 1; throw(ArgumentError("bad")))
        @test_throws ArgumentError _download_range_retrying("u", () -> "v", 0, 1; fetch = boom, pause = _ -> nothing)
        @test calls[] == 1
    end

    @testset "an expired URL is re-resolved at once, without waiting" begin
        fetch, urls = flaky(1, 410)
        resolves = Ref(0)
        bytes = _download_range_retrying(
            "old", () -> (resolves[] += 1; "new"), 0, 2;
            is_expiry = e -> e isa Downloads.RequestError && e.response.status == 410,
            fetch = fetch, pause = _ -> error("must not wait"),
        )
        @test bytes == UInt8[0, 1, 2]
        @test resolves[] == 1
        @test urls == ["old", "new"]
    end

    @testset "_download_range_resolving resolves before the first request" begin
        fetch, urls = flaky(2, 403)
        resolves = Ref(0)
        resolve = () -> (resolves[] += 1; "url$(resolves[])")
        bytes = _download_range_resolving(resolve, Returns(false), 0, 0; fetch = fetch, pause = _ -> nothing)
        @test bytes == UInt8[0]
        @test urls == ["url1", "url1", "url2"]
        @test resolves[] == 2
    end
end

@testitem "byte range responses are checked (offline)" begin
    using MRITestData: _check_range_response, Downloads

    response(status, headers = Pair{String, String}[]) =
        Downloads.Response("https", "https://example.com", status, "", headers)
    partial(range) = response(206, ["content-range" => range])

    @test _check_range_response(partial("bytes 10-19/100"), 10, 10, 19) === nothing
    @test _check_range_response(partial("bytes 10-19/*"), 10, 10, 19) === nothing
    @test _check_range_response(partial("bytes 90-99/100"), 10, 90, 120) === nothing   # end of file
    @test_throws "ignored the byte range" _check_range_response(response(200), 100, 10, 19)
    @test_throws "Content-Range" _check_range_response(response(206), 10, 10, 19)
    @test_throws "requested bytes 10-19" _check_range_response(partial("bytes 10-19/100"), 7, 10, 19)
    @test_throws "requested bytes 10-19" _check_range_response(partial("bytes 10-15/100"), 6, 10, 19)
    @test_throws "requested bytes 10-19" _check_range_response(partial("bytes 0-9/100"), 10, 10, 19)
    @test_throws Downloads.RequestError _check_range_response(response(403), 0, 10, 19)
end
