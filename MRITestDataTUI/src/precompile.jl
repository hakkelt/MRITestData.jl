@compile_workload begin
    # ── run_browser code path ────────────────────────────────────────────────────
    # app() opens a real terminal and cannot run at precompile time. record_app()
    # runs the same model+view+update! loop headlessly (no TTY, no raw mode) and
    # exercises the Base.invokelatest dispatch paths that app() uses internally —
    # the key gap that the direct view()/update!() calls below cannot reach.

    _pc_entries = find_datasets(source = (:ocmr, :cmrxrecon2024), offline = true)[[1, end]]

    # BrowserModel construction (covers _build_provider → InMemoryPagedProvider,
    # PagedDataTable, TextInput).
    _pc_model = BrowserModel(_pc_entries)

    # Run a two-frame headless app loop via record_app. This exercises the
    # Base.invokelatest paths inside the Tachikoma event loop (view, pre_render!,
    # update!, should_quit) that direct method calls cannot reach.
    # A quit KeyEvent on frame 1 stops the loop immediately after one render.
    _pc_tach = tempname() * ".tach"
    try
        record_app(
            BrowserModel(_pc_entries),
            _pc_tach;
            width = 120,
            height = 40,
            frames = 2,
            fps = 30,
            events = [(1, KeyEvent('q'))],
        )
    finally
        isfile(_pc_tach) && rm(_pc_tach)
    end

    # view() — covers render(pdt, …), render(_HELP_BAR, …), and the Tachikoma
    # Buffer/Rect machinery for the full browse layout.
    _pc_buf = Buffer(Rect(1, 1, 120, 40))
    _pc_frame = Frame(_pc_buf, Rect(1, 1, 120, 40), GraphicsRegion[], PixelSnapshot[])
    Tachikoma.view(_pc_model, _pc_frame)

    # update! — :browse stage key events (delegates to PagedDataTable).
    for _pc_key in [:up, :down, :pageup, :pagedown, :home, :end_key, :escape]
        Tachikoma.update!(_pc_model, KeyEvent(_pc_key))
    end
    Tachikoma.update!(_pc_model, KeyEvent('q'))
    Tachikoma.update!(_pc_model, KeyEvent('/'))
    Tachikoma.update!(_pc_model, KeyEvent('f'))

    # mouse event dispatch (:browse stage)
    Tachikoma.update!(_pc_model, MouseEvent(10, 5, mouse_left, mouse_press, false, false, false))

    # :confirm stage — set selected and render the confirmation overlay.
    _pc_model.selected = _pc_entries[1]
    _pc_model.stage = :confirm
    Tachikoma.view(_pc_model, _pc_frame)
    for _pc_ch in ['y', 'n', 'Y', 'N', 'q']
        Tachikoma.update!(_pc_model, KeyEvent(_pc_ch))
        _pc_model.quit = false
        _pc_model.stage = :confirm
    end
    Tachikoma.update!(_pc_model, KeyEvent(:escape))

    # :token stage — render the Synapse PAT overlay and exercise typing + escape.
    # :enter is excluded — it calls set_synapse_token! which writes the settings of the user.
    _pc_model.stage = :token
    _pc_model.selected = _pc_entries[1]
    Tachikoma.view(_pc_model, _pc_frame)
    Tachikoma.update!(_pc_model, KeyEvent('x'))
    Tachikoma.update!(_pc_model, KeyEvent(:escape))

    # :path stage — render path input overlay and test escape.
    # :enter is excluded — it starts a download.
    _pc_model.stage = :path
    _pc_model.selected = _pc_entries[1]
    Tachikoma.view(_pc_model, _pc_frame)
    Tachikoma.update!(_pc_model, KeyEvent(:escape))

    # :details stage — the extra-key pane, both the 'd' entry point from :browse and the
    # render/escape/quit paths.
    _pc_model.stage = :browse
    Tachikoma.update!(_pc_model, KeyEvent('d'))
    Tachikoma.view(_pc_model, _pc_frame)
    Tachikoma.update!(_pc_model, KeyEvent(:escape))
    _pc_model.stage = :details
    _pc_model.selected = _pc_entries[1]
    Tachikoma.update!(_pc_model, KeyEvent('q'))
    _pc_model.quit = false

    # Helper formatting used in _entry_row / _COLUMNS format callbacks.
    _ = _fmt_b0(3.0)
    _ = _fmt_b0(nothing)
    _ = _fmt_channels(18)
    _ = _fmt_channels(nothing)
    _ = _fmt_accel(2.8)
    _ = _fmt_accel(nothing)
    _ = _fmt_sampling(true)
    _ = _fmt_sampling(false)
    _ = _fmt_sampling(nothing)
    _ = _fmt_sampling("vista")
    _ = _fmt_size(1024)
    _ = _fmt_size(nothing)
    _ = _fmt_sym(:cartesian)
    _ = _fmt_sym(nothing)
end
