@testitem "catalog script: mridata.org pages (offline)" begin
    using MRITestData
    include(joinpath(pkgdir(MRITestData), "scripts", "update_catalogs.jl"))

    card(id; anatomy = "Knee", matrix = "320 x 288 x 210") = """
    <div class="card my-2"><table>
      <tr><td>Anatomy: </td> <td class="x"> $(anatomy) </td></tr>
      <tr><td>Fullysampled: </td> <td> Yes </td></tr>
      <tr><td>Uploader: </td> <td> someone </td></tr></table>
      <table><tr><th scope="row">UUID</th> <td>$(id)</td></tr>
      <tr><th>System Vendor</th> <td>GE MEDICAL SYSTEMS</td></tr>
      <tr><th>System Field Strength</th> <td>2.89362 T</td></tr>
      <tr><th>Number of Channels</th> <td>8</td></tr>
      <tr><th>Matrix Size</th> <td>$(matrix)</td></tr>
      <tr><th>Field Of View</th> <td>160 mm x 160 mm x 126.0 mm</td></tr>
      <tr><th>Flip Angle</th> <td>90 &deg;</td></tr>
      <tr><th>Echo Time</th> <td>9.7 ms</td></tr>
      <tr><th>Trajectory</th> <td>trajectoryType.CARTESIAN</td></tr>
      <tr><th>Protocol Name</th> <td>say "hi" for \$5</td></tr>
      <tr><th>Downloads</th> <td>3415</td></tr></table></div>"""
    ids = ["0000000$(i)-d1e5-4038-929e-0f230ddb33b7" for i in 1:3]
    page(cards...; total = 3) = "<h2>Total $(total) datasets</h2>" * join(cards)
    pages = [
        page(card(ids[2]), card(ids[1]; anatomy = "Hip")),
        page(card(ids[3]; matrix = "2 x 2 x 1")),
    ]

    datasets = scrape_mridata(n -> pages[n])
    add_sizes!(datasets) do urls
        # mridata.org counts requests to its own download addresses.
        @test !any(contains("//mridata.org"), urls)
        return [occursin(ids[3], u) ? nothing : 1000 for u in urls]
    end
    entries = mktemp() do path, io
        write(io, mridata_table(datasets))
        close(io)
        MRITestData._mridata_entries(path)
    end
    @test [e.id for e in entries] == ids
    @test [e.anatomy for e in entries] == [:other, :knee, :knee]
    @test [e.size_bytes for e in entries] == [1000, 1000, nothing]
    e = entries[2]
    @test (e.vendor, e.field_strength, e.receiver_channels) == (:ge, 3.0, 8)
    @test (e.trajectory, e.fully_sampled, e.acquisition_dim) == (:cartesian, true, 3)
    @test e.protocol_name == "say \"hi\" for \$5"
    @test (e.echo_time_ms, e.flip_angle_deg, e.repetition_time_ms) == (9.7, 90.0, nothing)
    @test (e.matrix_size, e.num_slices, e.slice_thickness_mm) == ((320, 288), 210, 0.6)
    @test (entries[3].matrix_size, entries[3].acquisition_dim) == (nothing, nothing)
    # Names of uploaders and the ever-changing download count are not published.
    @test !any(k -> occursin(r"uploader|downloads"i, k), keys(e.extra))

    @test_throws "the site states 4" scrape_mridata(n -> page(card(ids[1]); total = 4))
    @test_throws "does not state the number" scrape_mridata(n -> "<html>maintenance</html>")
    @test_throws "timeout" scrape_mridata(n -> n == 1 ? pages[1] : error("timeout"))
end

@testitem "catalog script: OCMR table (offline)" begin
    using MRITestData
    include(joinpath(pkgdir(MRITestData), "scripts", "update_catalogs.jl"))

    header = "file name,scn,smp,ech,dur,viw,sli,fov,sub,,slices"
    csv = join(
        [
            header, "fs_0001_1_5T.h5,15avan,fs,asy,shr,lax,ind,noa,vol,,1",
            "us_0014_3T.h5,30pris,pse,asy,lng,sax,mul,noa,vol,,8", ",,,,,,,,,,", "",
        ], "\r\n",
    )
    table = ocmr_table(csv, urls -> [occursin("fs_", u) ? 42 : nothing for u in urls])
    @test count('\n', table) == 3
    parse_entries = MRITestData._ocmr_entries
    entries = mktemp() do path, io
        write(io, table)
        close(io)
        parse_entries(path)
    end
    @test [e.id for e in entries] == ["fs_0001_1_5T", "us_0014_3T"]
    @test [e.size_bytes for e in entries] == [42, nothing]
    @test [e.num_slices for e in entries] == [1, 8]

    @test_throws "only 1 of 2 files have a size" check_table(parse_entries, table, 2)
    @test_throws "reads 2 of 3 entries" check_table(parse_entries, table, 3)
    @test_throws "unexpected OCMR header" ocmr_table("<html></html>")

    # One provider failing keeps its old table and does not stop the other.
    mktempdir() do dir
        write(joinpath(dir, "a"), "old")
        tables = ["a" => () -> error("timeout"), "b" => () -> "new"]
        @test @test_logs((:error, r"a is not updated"), write_tables(dir, tables)) == false
        @test read.(joinpath.(dir, ["a", "b"]), String) == ["old", "new"]
        @test write_tables(dir, ["a" => () -> "new"])
    end
end
