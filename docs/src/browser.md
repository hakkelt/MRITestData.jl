```@meta
CurrentModule = MRITestDataTUI
```

# Interactive browser

![The mridata-browser terminal UI — paging, the details pane, filters and the query language](assets/browser-demo.gif)

The package `MRITestDataTUI`, which is in the same repository, is a full-screen terminal browser
built on [Tachikoma.jl](https://github.com/kahliburke/Tachikoma.jl):

```julia
using Pkg
Pkg.add("MRITestDataTUI")

using MRITestDataTUI
run_browser()                          # browse all sources
run_browser(source = :ocmr)            # one source only
run_browser(anatomy = :knee)           # any filter of find_datasets
run_browser(offline = true)            # skip the network
```

Inside the browser:

- **↑ ↓** — move the selection; **PgUp/PgDn**, **Home/End** — change page.
- **`s`** (or **`/`**) — open the search / expression-query overlay (see
  [Query language](@ref)); Enter applies, Esc cancels.
- **`f`** — open the filter modal (per-column typed filters). On its column list, **`p`**
  cycles the highlighted column's missing-value filter (none → present → missing → none)
  and **`x`** clears every active filter (per-column, missing-value, and the expression
  query).
- **`c`** — open the column-visibility picker: **Space** toggles the highlighted column,
  **Enter** applies, **Esc** cancels. `"#"` (the row index) is always shown. The applied
  selection is restored on the next launch.
- **`1`-`9`** — sort by that column (toggles ascending/descending).
- **`d`** — open the details pane: a `keyword │ value │ description` table of every
  `extra` key the highlighted dataset carries (the keyword is also its
  filter name in `find_datasets`). `Esc`, `d`, or `q` closes it.
- **Enter** — select the highlighted dataset and start the download flow.
- **`q` / Esc** — quit without downloading.

Narrowing `run_browser(source = ...)` to a single source adds a couple of that
source's most useful fields as columns (e.g. OCMR gets a `scanner_model` column), see
[`run_browser`](@ref). After
selecting a dataset you confirm the download (`y`/`n`) and choose a destination path
(by default a file in the current directory). The browser downloads to the path you give
regardless of whether a default download path is configured.

## Standalone shell command

With Julia 1.12 or later, the browser can be installed as an app:

```julia
using Pkg
Pkg.Apps.add("MRITestDataTUI")
```

This makes the command `mridata-browser` in `~/.julia/bin`, which has to be on your `PATH`:

```sh
mridata-browser                     # browse every source
mridata-browser --offline           # no network
mridata-browser --source ocmr       # one source (repeatable)
mridata-browser --help
```

To install it from a clone of the repository, use
`Pkg.Apps.develop(path = "/path/to/MRITestData/MRITestDataTUI")`.

## Query language

The search overlay (`s`) takes conditions like these:

```
dataset=fastmri AND R<3
id='fs_*'
(anatomy=knee AND R<3) OR fully_sampled=true
dataset=ocmr AND size < 100M
R != nothing
```

```
or_expr  := and_expr (OR and_expr)*
and_expr := atom (AND atom)*
atom     := '(' or_expr ')' | field OP value
OP       := '=' | '!=' | '<' | '<=' | '>' | '>='
```

`AND`/`OR` are case-insensitive keywords and `AND` binds tighter than `OR`; parenthesize
to override. A value is a bare word, a `'single'`/`"double"`-quoted string, a number, or
the bare word `nothing` (also `null`/`missing`/`none`) meaning "no value" — `R = nothing`
finds entries without an acceleration, `R != nothing` the ones with. Numbers take a size
suffix `K`/`M`/`G` (1000-based) or `Ki`/`Mi`/`Gi` (1024-based) with an optional trailing
`B` (`size < 100M`); a lone trailing `T` is ignored, so `b0=3T` reads as `3`. A string
containing `*` is a case-insensitive glob (`*` matches any run of characters, anchored to
the whole value); without `*` it's an exact case-insensitive compare. `<`/`<=`/`>`/`>=`
compare numerically and never match a non-numeric or missing field.

`field` accepts any [`DatasetEntry`](@ref) field name, a friendly alias matching the
browser's column headers (`dataset`/`source`, `r`/`accel` → `acceleration`, `b0` →
`field_strength`, `channels` → `receiver_channels`, `frames` → `num_frames`, `size` →
`size_bytes`, `sampling` → the fully-sampled/pattern value the browser displays),
or a per-source `extra` key — all case-insensitive. An unknown field
is an error, as in the keyword form.

## Reference

```@docs
MRITestDataTUI
run_browser
```
