@testitem "query language: parser" begin
    using MRITestDataTUI: _QMISSING, parse_query_expr, QueryParseError, QCmp, QAnd, QOr

    number(node) = node.value.value

    @testset "single comparison, every operator" begin
        for (txt, op) in
            [("a=1", :eq), ("a!=1", :neq), ("a<1", :lt), ("a<=1", :lte), ("a>1", :gt), ("a>=1", :gte)]
            node = parse_query_expr(txt)
            @test node isa QCmp
            @test node.field == "a"
            @test node.op == op
            @test number(node) == 1.0
        end
    end

    @testset "AND binds tighter than OR; parens override" begin
        n = parse_query_expr("a=1 AND b=2 OR c=3")
        @test n isa QOr
        @test n.l isa QAnd
        n2 = parse_query_expr("a=1 AND (b=2 OR c=3)")
        @test n2 isa QAnd
        @test n2.r isa QOr
        # case-insensitive keywords, no spaces needed around operators
        n3 = parse_query_expr("a=1 and b<3")
        @test n3 isa QAnd
    end

    @testset "value forms" begin
        @test parse_query_expr("a='fs_*'").value == "fs_*"
        @test parse_query_expr("a=\"x y\"").value == "x y"
        @test parse_query_expr("a=bareword").value == "bareword"
        @test parse_query_expr("a=true").value === true
        @test parse_query_expr("a=false").value === false
        @test number(parse_query_expr("a=-1.5")) == -1.5
        # missing-value sentinel, however spelled
        for w in ("nothing", "null", "missing", "NOTHING")
            @test parse_query_expr("a=$w").value === _QMISSING
        end
    end

    @testset "size suffixes on numeric literals" begin
        @test number(parse_query_expr("size<100M")) == 100_000_000.0
        @test number(parse_query_expr("size<=2GiB")) == 2.0 * 1024^3
        @test number(parse_query_expr("size>500KB")) == 500_000.0
        @test number(parse_query_expr("size<1.5G")) == 1.5e9
        # a plain number is unchanged; a non-numeric word stays a bareword
        @test number(parse_query_expr("frames>10")) == 10.0
        @test parse_query_expr("anatomy=knee").value == "knee"
        # a lone trailing 'T' is ignored so field strength works; 'P' is not a suffix
        @test number(parse_query_expr("b0=3T")) == 3.0
        @test parse_query_expr("a=3P").value == "3P"
    end

    @testset "parse errors carry a usable message" begin
        @test_throws QueryParseError parse_query_expr("a=")
        @test_throws QueryParseError parse_query_expr("a=1 AND")
        @test_throws QueryParseError parse_query_expr("(a=1")
        @test_throws QueryParseError parse_query_expr("a='unterminated")
        @test_throws QueryParseError parse_query_expr("a 1")   # missing operator
        try
            parse_query_expr("a=")
        catch e
            @test e isa QueryParseError
            @test occursin("byte", sprint(showerror, e))
        end
    end
end

@testitem "query language: evaluation" begin
    using MRITestData
    using MRITestDataTUI: _compile_query_expr, parse_query_expr

    search(text) = filter(_compile_query_expr(parse_query_expr(text), list_sources()), find_datasets(offline = true))

    @testset "field aliases match the browser's column headers" begin
        fastmri_r = search("dataset=fastmri AND R<3")
        @test !isempty(fastmri_r)
        @test all(e -> e.source === :fastmri, fastmri_r)
        @test all(e -> e.acceleration !== nothing && e.acceleration < 3, fastmri_r)

        # keyword and string forms agree
        kw = find_datasets(; source = :fastmri, acceleration = <(3), offline = true)
        @test Set(e.id for e in fastmri_r) == Set(e.id for e in kw)

        b0 = search("b0=3")
        @test !isempty(b0)
        @test all(e -> e.field_strength == 3.0, b0)
    end

    @testset "values as they are displayed" begin
        entries = find_datasets(offline = true)
        # `none` is a value of `cardiac_sync`, not the lack of one.
        @test length(search("cardiac_sync=none")) == count(e -> e.cardiac_sync === :none, entries) > 0
        @test length(search("sampling='fully sampled'")) == count(e -> e.fully_sampled === true, entries)
        @test !isempty(search("sampling=undersampled"))
        # Text that looks like a number, and numbers in `extra`.
        @test !isempty(search("subject_id=2022061001"))
        @test length(search("contrasts=1")) == count(e -> get(e.extra, "contrasts", 0) == 1, entries) > 0
        @test !isempty(search("contrasts>1"))
    end

    @testset "size comparison with a suffix" begin
        small = search("dataset=ocmr AND size < 100M")
        @test !isempty(small)
        @test all(e -> e.size_bytes < 100_000_000, small)
    end

    @testset "nothing / not-nothing" begin
        all_e = find_datasets(; offline = true)
        with_r = search("R != nothing")
        without_r = search("R = nothing")
        @test all(e -> e.acceleration !== nothing, with_r)
        @test all(e -> e.acceleration === nothing, without_r)
        @test length(with_r) + length(without_r) == length(all_e)
        # `null`/`missing` are accepted spellings
        @test Set(e.id for e in search("R = null")) == Set(e.id for e in without_r)
        @test all(e -> e.contrast === nothing, search("contrast = missing"))
    end

    @testset "wildcard vs exact string match" begin
        glob = search("id='fs_*'")
        @test !isempty(glob)
        @test all(e -> startswith(e.id, "fs_"), glob)

        exact = search("anatomy=knee")
        @test !isempty(exact)
        @test all(e -> e.anatomy === :knee, exact)
        # exact match is case-insensitive but not a substring match
        @test isempty(search("anatomy=kne"))
    end

    @testset "AND/OR/parens combine like the grammar says" begin
        a = search("(anatomy=knee AND R<3) OR fully_sampled=true")
        b = filter(
            e -> (e.anatomy === :knee && e.acceleration !== nothing && e.acceleration < 3) ||
                e.fully_sampled === true, find_datasets(; offline = true),
        )
        @test Set(e.id for e in a) == Set(e.id for e in b)
    end

    @testset "extra-key field resolution" begin
        withmodel = filter(e -> haskey(e.extra, "slice_mode"), find_datasets(; source = :ocmr, offline = true))
        if !isempty(withmodel)
            want = withmodel[1].extra["slice_mode"]
            res = search("slice_mode='$(want)' AND source=ocmr")
            @test !isempty(res)
            @test all(e -> get(e.extra, "slice_mode", nothing) == want, res)
        end
    end

    @testset "unknown field" begin
        @test_throws "has the name definitely_not_a_field" search("definitely_not_a_field=1")
    end
end

@testitem "display: byte sizes" begin
    using MRITestDataTUI: _human_bytes
    # Binary prefixes: these sizes come from Content-Length / filesize and are
    # compared against on-disk footprints, so 1024-based units with IEC names.
    @test _human_bytes(0) == "0B"
    @test _human_bytes(1500) == "1.5KiB"
    @test _human_bytes(1_372_000_000) == "1.3GiB"
    @test _human_bytes(1024) == "1.0KiB"
end
