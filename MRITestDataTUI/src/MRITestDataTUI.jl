"""
    MRITestDataTUI

A terminal browser for the datasets of [MRITestData.jl](https://github.com/hakkelt/MRITestData.jl):
[`run_browser`](@ref) from Julia, or the shell command `mridata-browser`.
"""
module MRITestDataTUI

using MRITestData:
    MRITestData, DatasetEntry, cache_path, download_original, find_datasets, is_cached, list_sources
using PrecompileTools: @compile_workload
using Scratch: @get_scratch!
using Tachikoma:
    Tachikoma, Block, Buffer, Frame, GraphicsRegion, KeyEvent, Model, MouseEvent, PagedDataTable,
    PixelSnapshot, Rect, Span, StatusBar, TextInput, app, bottom, center,
    col_right, handle_key!, handle_mouse!, inner, mouse_left, mouse_press, pdt_set_provider!,
    record_app, render, right, set_char!, set_string!, set_text!, text, tstyle
using Tachikoma.Paged: InMemoryPagedProvider, PagedColumn, pdt_fetch!

include("display.jl")
include("query_language.jl")
include("browser.jl")
include("precompile.jl")

export run_browser

end # module
