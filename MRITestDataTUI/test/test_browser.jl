@testitem "Browse: provider + column mapping (offline)" begin
    using MRITestData
    using MRITestDataTUI: _build_provider, _entry_row, _COLUMNS
    using Tachikoma.Paged: column_defs, fetch_page, supports_search, supports_filter,
        PageRequest, ColumnFilter, filter_contains, sort_none

    entries = find_datasets(; offline = true)
    @test !isempty(entries)
    n = length(entries)

    provider, columns = _build_provider(entries)

    @testset "column definitions" begin
        cols = column_defs(provider)
        @test length(cols) == length(_COLUMNS)
        @test cols[1].name == "#"
        @test any(c -> c.name == "Size", cols)
        @test supports_search(provider)
        @test supports_filter(provider)
    end

    @testset "row carries source index in column 1" begin
        row = _entry_row(7, entries[7])
        @test row[1] == 7
        @test row[2] == String(entries[7].source)
        @test row[3] == entries[7].id
    end

    @testset "fetch_page pages and preserves index column" begin
        req = PageRequest(1, 20, 0, sort_none, Dict{Int, ColumnFilter}(), "")
        result = fetch_page(provider, req)
        @test result.total_count == n
        @test length(result.rows) == min(20, n)
        # column 1 of each row maps back to the correct DatasetEntry id
        for r in result.rows
            idx = r[1]
            @test entries[idx].id == r[3]
        end
    end

    @testset "fetch_page filter narrows results" begin
        # filter the Source column (col 2) to mridata.org
        filters = Dict(2 => ColumnFilter(filter_contains, "mridata"))
        req = PageRequest(1, 1000, 0, sort_none, filters, "")
        result = fetch_page(provider, req)
        @test result.total_count == count(e -> e.source === :mridata, entries)
        for r in result.rows
            @test occursin("mridata", lowercase(r[2]))
        end
    end
end

@testitem "Browse: R column is numeric — sorts missing last, filters exclude them" begin
    using MRITestData
    using MRITestDataTUI: _build_provider, _COLUMNS, _fmt_accel
    using Tachikoma.Paged: fetch_page, PageRequest, sort_asc, ColumnFilter, filter_lt, apply_filter

    @test _fmt_accel(nothing) == ""
    @test _fmt_accel(NaN) == ""
    @test _fmt_accel(2.0) == "×2.0"

    rcol = findfirst(c -> c.name == "R", _COLUMNS)
    @test _COLUMNS[rcol].col_type == :numeric

    entries = find_datasets(; offline = true)
    provider, cols = _build_provider(entries)
    prov_rcol = findfirst(c -> c.name == "R", cols)
    req = PageRequest(1, length(entries), prov_rcol, sort_asc, Dict{Int, ColumnFilter}(), "")
    res = fetch_page(provider, req)
    vals = [r[prov_rcol] for r in res.rows]
    @test all(v -> v isa Float64, vals)   # no `nothing` reaches the provider column
    # Sorting ascending never throws (would with a mixed Nothing/Float64 column) and puts
    # unknown acceleration (NaN) after every real value.
    known = filter(!isnan, vals)
    @test issorted(known)
    @test all(isnan, vals[(length(known) + 1):end])

    @test apply_filter(filter_lt, "3", NaN, :numeric) == false
end

@testitem "Browse: source-adaptive extra columns (offline)" begin
    using MRITestData
    using MRITestDataTUI: _build_provider, _source_columns, _BROWSE_HIGHLIGHTS, BrowserModel
    using Tachikoma.Paged: column_defs

    # A single-source session gains that source's highlight columns.
    ocmr_only = find_datasets(; source = :ocmr, offline = true)
    cols, keys = _source_columns(ocmr_only)
    @test keys == _BROWSE_HIGHLIGHTS[:ocmr]
    @test all(k -> any(c -> c.name == k, cols), keys)
    @test length(cols) == 14 + length(keys)

    provider, pcols = _build_provider(ocmr_only)
    @test pcols == cols
    @test column_defs(provider) == cols

    m = BrowserModel(ocmr_only)
    @test m.columns == cols

    # A multi-source session (or one with no highlights, e.g. CMRxRecon-300) keeps the
    # base 14 columns — no highlight leaks in from a source not actually present.
    base_cols, base_keys = _source_columns(find_datasets(; offline = true))
    @test isempty(base_keys)
    @test length(base_cols) == 14
    cmrx300_cols, cmrx300_keys = _source_columns(find_datasets(; source = :cmrxrecon300, offline = true))
    @test isempty(cmrx300_keys)
end

@testitem "Browse: details pane (offline)" begin
    using MRITestData
    using MRITestDataTUI: BrowserModel, _update_browse!, _update_details!
    using Tachikoma: KeyEvent

    ocmr_only = find_datasets(; source = :ocmr, offline = true)
    m = BrowserModel(ocmr_only)
    m.pdt.selected = 1   # a valid row so `d` finds an entry to show

    # 'd' from :browse opens the pane on the selected entry.
    _update_browse!(m, KeyEvent('d'))
    @test m.stage === :details
    @test m.selected !== nothing

    # Esc closes it without quitting; 'd' also closes it (toggle).
    _update_details!(m, KeyEvent(:escape))
    @test m.stage === :browse
    @test m.selected === nothing

    m.stage = :details
    m.selected = ocmr_only[1]
    _update_details!(m, KeyEvent('d'))
    @test m.stage === :browse

    # 'q' from :details closes the pane (does NOT quit the app — it's a read-only view and
    # 'q' isn't advertised there).
    m.stage = :details
    m.selected = ocmr_only[1]
    _update_details!(m, KeyEvent('q'))
    @test m.stage === :browse
    @test m.selected === nothing
    @test !m.quit
end

@testitem "Browse: sampling/header/token modal (offline)" begin
    using MRITestData
    using MRITestDataTUI: _sampling_value, _fmt_sampling, _header_title,
        BrowserModel, _update_token!
    using Tachikoma: KeyEvent

    @testset "sampling column renders the same concept the same way" begin
        fully = DatasetEntry(; source = :ocmr, id = "x", name = "x", fully_sampled = true, location = MRITestData.FileLocation(""))
        under = DatasetEntry(;
            source = :ocmr, id = "y", name = "y", fully_sampled = false,
            undersampling_pattern = :pseudo_random, location = MRITestData.FileLocation(""),
        )
        ubool = DatasetEntry(; source = :mridata, id = "z", name = "z", fully_sampled = false, location = MRITestData.FileLocation(""))
        unkwn = DatasetEntry(; source = :mridata, id = "w", name = "w", location = MRITestData.FileLocation(""))
        @test _fmt_sampling(_sampling_value(fully)) == "fully sampled"   # explicit, no glyphs
        @test _fmt_sampling(_sampling_value(under)) == "pseudo_random"
        @test _fmt_sampling(_sampling_value(ubool)) == "undersampled"
        @test _fmt_sampling(_sampling_value(unkwn)) == "?"
    end

    @testset "header shows filtered count only when narrowed" begin
        @test _header_title(100, 100) == "MRI Datasets (100)"
        @test _header_title(100, 12) == "MRI Datasets (12 / 100)"
    end

    @testset ":token stage accepts input and Esc returns without saving" begin
        m = BrowserModel(find_datasets(; source = :cmrxrecon2024, offline = true))
        m.stage = :token
        _update_token!(m, KeyEvent('p'))
        _update_token!(m, KeyEvent('w'))
        @test MRITestDataTUI.text(m.token_input) == "pw"
        _update_token!(m, KeyEvent(:escape))      # Esc: back to confirm, no set_synapse_token!
        @test m.stage == :confirm
    end
end

@testitem "browse: quitting records why" begin
    using MRITestData
    using MRITestDataTUI: BrowserModel, DownloadRequest, _quit!

    entries = [DatasetEntry(; source = :ocmr, id = "x", name = "X", location = MRITestData.FileLocation(""))]

    m = BrowserModel(entries)
    @test m.request === nothing
    _quit!(m)
    @test m.quit
    @test m.request === nothing          # a plain quit leaves no work behind

    m2 = BrowserModel(entries)
    _quit!(m2, DownloadRequest(entries[1], "/tmp/out.h5"))
    @test m2.quit
    @test m2.request isa DownloadRequest
    @test m2.request.dest == "/tmp/out.h5"
    @test m2.request.entry.id == "x"
end

@testitem "browse: filters are those of find_datasets" begin
    using MRITestDataTUI
    # Errors before the terminal is opened.
    @test_throws "has the name nope" run_browser(offline = true, nope = 1)
    @test_throws "is not one of" run_browser(offline = true, anatomy = :nope)
end

@testitem "browse: arguments of the app" begin
    using MRITestData: list_sources
    using MRITestDataTUI: _USAGE, _parse_arguments

    @test _parse_arguments(String[]) === (; source = missing, offline = false)
    @test _parse_arguments(["--offline"]) === (; source = missing, offline = true)
    @test _parse_arguments(["--source", "ocmr", "--offline", "--source=m4raw"]) ==
        (; source = [:ocmr, :m4raw], offline = true)
    @test _parse_arguments(["--offline", "--help"]) === _parse_arguments(["-h"]) === nothing
    @test_throws "--source needs a name" _parse_arguments(["--source"])
    @test_throws "unknown argument --ofline" _parse_arguments(["--ofline"])
    @test all(s -> occursin(String(s.name), _USAGE), list_sources())
end

@testitem "browse: _build_provider row subset + column visibility" begin
    using MRITestData
    using MRITestDataTUI: _build_provider
    using Tachikoma.Paged: fetch_page, PageRequest, sort_none, ColumnFilter

    entries = [
        DatasetEntry(; source = :ocmr, id = "e$i", name = "Entry $i", anatomy = :heart, location = MRITestData.FileLocation(""))
            for i in 1:10
    ]

    # `indices` are positions into `entries`, not renumbered — "#" carries the *global*
    # index so a downstream `_selected_entry` still maps back into `entries` correctly.
    provider, cols = _build_provider(entries, [3, 7, 9])
    @test cols[1].name == "#"
    req = PageRequest(1, 10, 0, sort_none, Dict{Int, ColumnFilter}(), "")
    res = fetch_page(provider, req)
    @test res.total_count == 3
    @test [r[1] for r in res.rows] == [3, 7, 9]
    idcol = findfirst(c -> c.name == "ID", cols)
    @test [r[idcol] for r in res.rows] == ["e3", "e7", "e9"]

    # `visible` projects down to a chosen set of columns; "#" is always kept regardless.
    provider2, cols2 = _build_provider(entries; visible = ["ID", "Anatomy"])
    @test [c.name for c in cols2] == ["#", "ID", "Anatomy"]
    res2 = fetch_page(provider2, PageRequest(1, 10, 0, sort_none, Dict{Int, ColumnFilter}(), ""))
    @test length(res2.rows[1]) == 3
end

@testitem "browse: query overlay narrows rows; a bad expression leaves query_error set" begin
    using MRITestData
    using MRITestDataTUI: BrowserModel, _update_query!
    using Tachikoma: KeyEvent

    entries = find_datasets(; offline = true)
    m = BrowserModel(entries)
    total = m.pdt.total_count
    @test total == length(entries)

    MRITestDataTUI.set_text!(m.expr_input, "dataset=fastmri")
    _update_query!(m, KeyEvent(:enter))
    @test m.stage === :browse
    @test m.active_query == "dataset=fastmri"
    @test m.pdt.total_count == count(e -> e.source === :fastmri, entries)
    @test m.pdt.total_count < total

    # Enter on empty text clears the active query and restores the full row set.
    m.stage = :query
    MRITestDataTUI.set_text!(m.expr_input, "")
    _update_query!(m, KeyEvent(:enter))
    @test m.active_query_indices === nothing
    @test m.pdt.total_count == total

    # An invalid expression stays in :query with an error message; the table is untouched.
    m.stage = :query
    MRITestDataTUI.set_text!(m.expr_input, "dataset=")
    _update_query!(m, KeyEvent(:enter))
    @test m.stage === :query
    @test !isempty(m.query_error)
    @test m.pdt.total_count == total

    # Esc backs out without applying, leaving the previous state alone.
    m.query_error = ""
    _update_query!(m, KeyEvent(:escape))
    @test m.stage === :browse
    @test m.pdt.total_count == total
end

@testitem "browse: column-visibility picker toggles and applies" begin
    using MRITestData
    using MRITestDataTUI: BrowserModel, _update_columns!, _selected_entry, _source_columns
    using Tachikoma: KeyEvent

    entries = find_datasets(; source = :ocmr, offline = true)
    m = BrowserModel(entries)
    m.pdt.selected = 1
    sel_before = _selected_entry(m)

    all_columns, _ = _source_columns(m.entries)
    toggleable = filter(c -> c.name != "#", all_columns)
    m.column_toggle = fill(true, length(toggleable))
    m.column_cursor = 1

    _update_columns!(m, KeyEvent(' '))   # toggle off the first toggleable column
    @test m.column_toggle[1] == false
    _update_columns!(m, KeyEvent(:enter))
    @test m.stage === :browse
    @test toggleable[1].name ∉ [c.name for c in m.columns]
    @test any(c -> c.name == "#", m.columns)   # "#" always kept

    # Selection still maps back to the same entry after the column set shrinks.
    sel_after = _selected_entry(m)
    @test sel_after !== nothing
    @test sel_after.id == sel_before.id
end

@testitem "browse: 's' and '/' open the search overlay, 'c' the column picker" begin
    using MRITestData
    using MRITestDataTUI: BrowserModel
    using Tachikoma: KeyEvent
    import Tachikoma: update!

    for key in ('s', '/')
        m = BrowserModel(find_datasets(; source = :ocmr, offline = true))
        @test m.stage === :browse
        update!(m, KeyEvent(key))
        @test m.stage === :query
    end

    m = BrowserModel(find_datasets(; source = :ocmr, offline = true))
    update!(m, KeyEvent('c'))
    @test m.stage === :columns
end

@testitem "browse: details pane renders the keyword/value/description table" begin
    using MRITestData
    using MRITestDataTUI: BrowserModel, _render_details!, _wrap_text
    using Tachikoma: Buffer, Rect, Frame, GraphicsRegion, PixelSnapshot

    @testset "word wrap" begin
        @test _wrap_text("one two three", 100) == ["one two three"]
        @test _wrap_text("aaaa bbbb cccc dddd", 9) == ["aaaa bbbb", "cccc dddd"]
        @test _wrap_text("supercalifragilistic short", 8) == ["supercalifragilistic", "short"]
        @test _wrap_text("", 10) == [""]
    end

    # OCMR carries extra keys with descriptions, so the pane has a populated table.
    ocmr = find_datasets(; source = :ocmr, offline = true)
    m = BrowserModel(ocmr)
    m.stage = :details
    m.selected = ocmr[1]
    for width in (140, 70)   # description column adapts to the modal width
        buf = Buffer(Rect(0, 0, width, 45))
        f = Frame(buf, Rect(0, 0, width, 45), GraphicsRegion[], PixelSnapshot[])
        _render_details!(m, f.area, buf)   # must not throw
    end
end

@testitem "browse: filter modal present/missing cycle and 'clear all'" begin
    using MRITestData
    using MRITestDataTUI: BrowserModel, _column_present, _cycle_missingness_filter!, _clear_all_filters!
    using Tachikoma: KeyEvent
    import Tachikoma: update!

    entries = find_datasets(; offline = true)
    m = BrowserModel(entries)
    total = m.pdt.total_count

    chan_col = findfirst(c -> c.name == "Channels", m.columns)
    present = count(e -> _column_present(e, "Channels"), entries)

    # none → present
    _cycle_missingness_filter!(m, chan_col)
    @test m.missingness_filters["Channels"] === :present
    @test m.pdt.total_count == present
    @test m.pdt.total_count < total

    # present → missing
    _cycle_missingness_filter!(m, chan_col)
    @test m.missingness_filters["Channels"] === :missing
    @test m.pdt.total_count == total - present

    # missing → none
    _cycle_missingness_filter!(m, chan_col)
    @test isempty(m.missingness_filters)
    @test m.pdt.total_count == total

    # compose an expression query + a restriction, then clear everything
    MRITestDataTUI.set_text!(m.expr_input, "dataset=ocmr")
    update!(m, KeyEvent(:enter))
    _cycle_missingness_filter!(m, findfirst(c -> c.name == "R", m.columns))
    @test m.pdt.total_count < total
    _clear_all_filters!(m)
    @test m.pdt.total_count == total
    @test isempty(m.missingness_filters)
    @test m.active_query == ""
    @test m.active_query_indices === nothing
end

@testitem "browse: an unknown field in a query is shown as an error" begin
    using MRITestData
    using MRITestDataTUI: MRITestDataTUI, BrowserModel, _update_query!
    using Tachikoma: KeyEvent

    m = BrowserModel(find_datasets(source = :ocmr, offline = true))
    m.stage = :query
    MRITestDataTUI.set_text!(m.expr_input, "anatomi=knee")
    _update_query!(m, KeyEvent(:enter))
    @test m.stage === :query
    @test contains(m.query_error, "anatomi")
end

@testitem "browser: a download never replaces or deletes files (offline)" begin
    using MRITestData: DatasetEntry, FileLocation
    using MRITestDataTUI: _download_to

    withenv("XDG_CONFIG_HOME" => mktempdir(), "HOME" => mktempdir()) do
        mktempdir() do tmp
            source, calibration = joinpath(tmp, "source"), joinpath(tmp, "calibration")
            write(source, "data")
            write(calibration, "calib")
            file(path) = FileLocation("file://" * path; size = filesize(path))
            e = DatasetEntry(;
                source = :cmrxrecon300, id = "A/P001/x", name = "x", file_format = :matlab_v73,
                location = file(source), calibration = file(calibration),
            )
            get_file(dest) = redirect_stdout(() -> _download_to(dest, e; progress = false), devnull)

            folder = joinpath(tmp, "results")
            mkpath(folder)
            write(joinpath(folder, "mine.txt"), "mine")
            path = get_file(folder)
            @test dirname(path) == folder && read(path, String) == "data"
            @test read(joinpath(folder, "mine.txt"), String) == "mine"
            @test length(readdir(folder)) == 3      # with the calibration file, and no other folder

            @test_throws "exists already" get_file(joinpath(folder, "mine.txt"))
            @test read(joinpath(folder, "mine.txt"), String) == "mine"

            path = get_file(joinpath(tmp, "new", "scan.mat"))
            @test sort(readdir(dirname(path))) == ["scan.mat", "scan_calib.mat"]
            @test read(joinpath(dirname(path), "scan_calib.mat"), String) == "calib"

            Sys.iswindows() || @test get_file("~/scan.mat") == joinpath(homedir(), "scan.mat")
        end
    end
end
