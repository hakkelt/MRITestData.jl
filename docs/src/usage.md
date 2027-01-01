# Usage

New to raw k-space, ISMRMRD or the catalog vocabulary? Read [Concepts & data model](@ref)
first, then the [Tutorial](@ref) for an end-to-end walk-through. This page is the
reference for every user-facing feature. Archive-fetching mechanics and maintainer
scripts are in [Internals & maintainer notes](@ref).

!!! warning "Data source terms of use"
    MRITestData downloads files from external repositories. Each source has its own
    terms you must agree to **before** using the data in your work — see
    [Licensing & legal](@ref) for the full list and citations. Call
    `MRITestData.dismiss_terms_notice!()` to suppress the startup reminder once you
    have reviewed them.

## Discovering datasets

Two entry points:

| Function | Scope | Matches on |
|---|---|---|
| [`list_datasets`](@ref)`(source; filters...)` | **one** source | core [`DatasetEntry`](@ref) fields |
| [`query`](@ref)`(; sources = …, filters...)` | **one or several** sources (all by default) | core fields **+** `extra` keys **+** `text` free-text search |

```julia
using MRITestData

list_sources()                                    # every supported source
list_datasets(OCMR_SOURCE; fully_sampled = true)
list_datasets(MRIDATA; anatomy = :knee, field_strength = 3.0)
```

### Filters

A filter matches a [`DatasetEntry`](@ref) field by a scalar (`==`), a vector/tuple
(membership), or a predicate function:

```julia
list_datasets(MRIDATA; receiver_channels = c -> c !== nothing && c >= 8)
list_datasets(OCMR_SOURCE; field_strength = (1.5, 3.0))
```

Field names, value vocabularies and units follow the **DICOM** standard wherever DICOM
has an attribute for the concept (`anatomy` is Body Part Examined, `contrast` is
Acquisition Contrast, …); seven fields with no DICOM equivalent are documented
extensions. See [Taxonomy](@ref).

Many fields are optional, and `nothing` is their honest value when a source records
none. `nothing` is therefore a **value to match**, not a wildcard — use it to find
entries where something is unknown. To not filter on a field, omit the keyword or pass
`missing`:

```julia
list_datasets(FASTMRI; receiver_channels = nothing)   # channel count not recorded
list_datasets(OCMR_SOURCE; fully_sampled = nothing)   # sampling status unknown
list_datasets(MRIDATA; vendor = missing)              # no filter — same as omitting it
```

### Searching across sources

[`query`](@ref) searches **one or several** sources at once with the same filter
vocabulary. Unknown keywords are matched against each entry's `extra` metadata, and
`text` does a case-insensitive substring (or `Regex`/predicate) search over the name,
id, and string-valued `extra` fields:

```julia
query(; anatomy = :knee, fully_sampled = true)        # every source
query(; sources = OCMR_SOURCE, field_strength = (1.5, 3.0))
query(; text = "prisma")                              # free-text
query(; cohort = :patient)                            # patients, not volunteers
query(; sources = OCMR_SOURCE, scanner_model = "Siemens MAGNETOM Sola")   # an OCMR `extra` field
```

The `missing`/`nothing` distinction applies to `extra` keys too: a key the entry does
not carry reads as `nothing`. Use [`extra_schema`](@ref)`(source)` to see which keys a
source carries.

### String queries

[`query`](@ref) also has a string-expression form for compound conditions that don't fit
one flat keyword filter — the same language the browser's `s` search overlay uses:

```julia
query("dataset=fastmri AND R<3")
query("id='fs_*'")
query("(anatomy=knee AND R<3) OR fully_sampled=true")
query("dataset=ocmr AND size < 100M")
query("R != nothing")                     # only entries with a known acceleration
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
`approx_size_bytes`, `sampling` → the fully-sampled/pattern value the browser displays),
or a per-source `extra` key — all case-insensitive. `strict = true` errors on an unknown
field instead of `@warn`ing and matching nothing, same as the keyword form.

## Interactive browser

![The mridata-browser terminal UI — paging, the details pane, filters and the query language](assets/browser-demo.gif)

MRITestData ships a full-screen terminal browser built on
[Tachikoma.jl](https://github.com/kahliburke/Tachikoma.jl)'s `PagedDataTable`. Call it
from the Julia REPL:

```julia
using MRITestData
run_browser()                          # browse all sources
run_browser(; sources = OCMR_SOURCE)   # one source only
run_browser(; offline = true)          # skip the network
```

Inside the browser:

- **↑ ↓** — move the selection; **PgUp/PgDn**, **Home/End** — change page.
- **`s`** (or **`/`**) — open the search / expression-query overlay (see
  [String queries](@ref)); Enter applies, Esc cancels.
- **`f`** — open the filter modal (per-column typed filters). On its column list, **`p`**
  cycles the highlighted column's missing-value filter (none → present → missing → none)
  and **`x`** clears every active filter (per-column, missing-value, and the expression
  query).
- **`c`** — open the column-visibility picker: **Space** toggles the highlighted column,
  **Enter** applies, **Esc** cancels. `"#"` (the row index) is always shown. The applied
  selection is persisted in `LocalPreferences.toml` and restored on the next launch.
- **`1`-`9`** — sort by that column (toggles ascending/descending).
- **`d`** — open the details pane: a `keyword │ value │ description` table of every
  `extra` key the highlighted dataset carries (the keyword is also its
  `query`/`list_datasets` filter name; the description column wraps). `Esc`, `d`, or `q`
  closes it (no download quit from the details pane).
- **Enter** — select the highlighted dataset and start the download flow.
- **`q` / Esc** — quit without downloading.

Narrowing `run_browser(; sources = ...)` to a single source adds a couple of that
source's most useful `extra` fields as real, sortable/filterable columns (e.g. OCMR
gets a `scanner_model` column) — see [`run_browser`](@ref) for the full list; they're
also toggleable from the column picker and queryable by their `extra_schema` key. After
selecting a dataset you confirm the download (`y`/`n`) and choose a destination path
(default `<current directory>/<id>.h5`). The browser downloads to the path you give
regardless of whether a default download path is configured.

### Standalone shell command

MRITestData can also be installed as a standalone `mridata-browser` command:

```julia
using Pkg
Pkg.Apps.add("MRITestData")                  # from the registry
Pkg.Apps.develop(path = "/path/to/MRITestData")   # from a local clone
```

With `~/.julia/bin` on your `PATH`:

```sh
mridata-browser                     # browse every source
mridata-browser --offline           # bundled index, no network
mridata-browser --source ocmr       # one source (repeatable; names match `source_name`)
```

## The self-updating index

`MRIDATA` and `OCMR_SOURCE` are backed by an **index** fetched from upstream and cached
in a scratchspace:

- **OCMR** — the authoritative `ocmr_data_attributes.csv` from OCMR's S3 bucket.
- **mridata.org** — scraped from `mridata.org/list` (the site has no JSON API).

The index is downloaded on first use, then refreshed automatically once older than
[`MRITestData.INDEX_TTL_DAYS`](@ref) (default 30 days). On any network failure the
bundled index that ships with the package is used instead, so discovery always works
offline. The other five sources ship a **static** committed index and behave identically
online and offline (`refresh_index` is a no-op that reports the path).

```julia
refresh_index(OCMR_SOURCE)     # force a refresh now
refresh_index()                # every source
index_age_days(OCMR_SOURCE)    # nothing if never fetched (bundled fallback in use)

list_datasets(OCMR_SOURCE; offline = true)   # skip the network entirely

MRITestData.INDEX_TTL_DAYS[] = 7             # refresh weekly
```

## Downloading and caching

### Choosing where downloads go

Nothing is downloaded until you configure a destination once (persisted in
`LocalPreferences.toml`):

```julia
MRITestData.set_download_path!("/data/mri")   # download into this directory
MRITestData.set_download_path!(:cache)        # …or the per-package Scratch cache
MRITestData.get_download_path()               # current value (`nothing` until set)
MRITestData.unset_download_path!()            # forget it — downloads refused again
```

Until then [`download_dataset`](@ref), [`copy_dataset`](@ref) and an entry-based
[`load_raw`](@ref) throw. Everything below the download path — the `.part` staging
files, `.meta.toml` sidecars and the cached ISMRMRD conversions — lives under whichever
location you pick.

```julia
entry = first(list_datasets(OCMR_SOURCE; fully_sampled = true))
path  = download_dataset(entry)            # -> configured location, returns the local path
```

Downloads stream to a temporary `.part` file and are renamed atomically on success, so
an interrupted transfer never poisons the cache. A `ProgressMeter` bar is shown by
default (`progress = false` to opt out). A `max_bytes` guard prevents accidentally
pulling a very large file:

```julia
download_dataset(entry; progress = false, max_bytes = 2_000_000_000)
```

Pass `path` for a one-off destination without changing the default (this also works
before any default is configured):

```julia
download_dataset(entry; path = "/tmp/mri")   # -> /tmp/mri/<id>.h5
```

For archive-backed sources this fetches **only the requested file's bytes** via HTTP
range requests — see [Internals: random-access extraction](@ref) and the
[disk-footprint reference](@ref "Disk-footprint reference").

Cache management:

```julia
cache_path(entry); is_cached(entry)
clear_cache()                       # all sources
clear_cache(; source = OCMR_SOURCE) # one source
```

[`copy_dataset`](@ref) ensures a file is available at a path of your choice, copying
from the cache without an HTTP request when it is already present and unmodified:

```julia
copy_dataset(entry; dest = "/data/my_scan.h5")
```

## Loading the raw data

[`load_raw`](@ref) accepts an ISMRMRD file **path** *or* a
[`DatasetEntry`](@ref)/[`DatasetHandle`](@ref) directly (downloaded and cached on first
use) and always returns a
[`RawAcquisitionData`](https://magneticresonanceimaging.github.io/MRIReco.jl/latest/acquisitionData/#Raw-Data):

```julia
raw = load_raw(entry)        # profiles + parsed XML header
```

See [What `load_raw` returns](@ref) for the structure and the axis conventions. This
works uniformly for every source: ISMRMRD sources load directly; `.mat` and
fastMRI-layout sources are converted to a cached ISMRMRD file transparently.

### Per-source notes

| Source | Native format | On load | Reconstruct with |
|---|---|---|---|
| `MRIDATA` | ISMRMRD `.h5` | direct | direct FFT |
| `OCMR_SOURCE` | ISMRMRD `.h5` | direct | direct FFT (`fs_*`) / CG-SENSE (`us_*`) |
| `CMRXRECON2024` | MATLAB v7.3 `.mat` | → cached Cartesian ISMRMRD | direct FFT (fully sampled) |
| `CMRXRECON300` | MATLAB v7.3 `.mat` (`Recon_ks` + `Calib`) | → cached ISMRMRD, marked **undersampled**, ACS lines included | **CG-SENSE** with the ACS |
| `USC_SPEECH` | MRD/ISMRMRD `.h5` (spiral + trajectory + DCF) | direct, **non-Cartesian** | non-Cartesian (NUFFT + DCF) |
| `M4RAW` | fastMRI HDF5 | → cached Cartesian ISMRMRD (all-true mask) | direct FFT |
| `FASTMRI` | fastMRI HDF5 | → cached ISMRMRD; train/val and `multicoil_test_full` fully sampled, other test files masked | direct FFT / CG-SENSE (test, prostate, breast) |

- **CMRxRecon coils.** CMRxRecon2024 is SVD-compressed to 10 virtual channels
  (`entry.coil_data == :derived`; physical count in `entry.extra["multi_coil_elements"]`).
  CMRxRecon-300 keeps its 30 physical channels.
- **CMRxRecon FOV.** Not shipped upstream; a placeholder (matrix size in mm) is written
  while the encoding/recon matrix reflects the true dimensions.
- **CMRxRecon raw arrays.** `MRITestData.load_mat(entry)` returns the `.mat` contents as
  a `Dict` (e.g. `d["kspace_full"]`) if you want to bypass the ISMRMRD conversion.
- **CMRxRecon data types.** The six CMRxRecon2024 series (Cine, Mapping, Tagging, Aorta,
  Flow2d, BlackBlood) and the CMRxRecon-300 series (Cine SAX/LAX, T1/T2 map) are
  decomposed onto `contrast`/`orientation`/`sequence`/`quantitative`/`cardiac_sync`/… —
  see [Dataset contents](@ref) for the full per-series table and filter examples.

### fastMRI: form-gated credentials

Access is form-gated. Fill the request form at
[fastmri.med.nyu.edu](https://fastmri.med.nyu.edu); the confirmation email contains AWS
S3 **pre-signed URLs** (one per anatomy + coil type + split), valid **90 days**.
Register them all at once with [`set_fastmri_urls!`](@ref) — pass the whole email body
or just the `curl` block:

```julia
using MRITestData

MRITestData.set_fastmri_urls!(read("fastmri_email.txt", String))
MRITestData.fastmri_url_expires()    # DateTime UTC, or nothing if not stored

# After the offset map is committed (maintainer task), use the standard API:
entries = list_datasets(FASTMRI; offline = true, anatomy = :knee)
raw     = load_raw(first(entries))
```

Until a populated `data/fastmri_map.csv` is committed, `list_datasets(FASTMRI)` is empty
even with valid URLs — building it is a maintainer task
([Internals & maintainer notes](@ref)). When credentials expire, request new links and
call `set_fastmri_urls!` again.

## Reconstruction with Ristretto

MRITestData yields a `RawAcquisitionData` and stops there. Reconstruction is
left to a dedicated package such as
[Ristretto.jl](https://github.com/hakkelt/Ristretto.jl) (Julia 1.11 or later): convert to an
`AcquisitionInfo` and reconstruct.

### Fully-sampled data → direct reconstruction

```julia
using MRITestData, Ristretto

entry = first(list_datasets(OCMR_SOURCE; fully_sampled = true))
acq   = AcquisitionInfo(load_raw(entry))

img = reconstruct(acq, DirectReconstruction(; coil_combination = RootSumSquares()))
```

The image has named axes: `:x`, `:y` (and `:z`), then one for each encoding counter that
varies in the file, such as `:time` for cine phases or `:contrast` for the frames and
weightings of a CMRxRecon file. `dimnames(img)` lists them, `img[time = 1]` selects along one,
and `unname(img)` returns the plain array. Without `coil_combination` and without
sensitivity maps, `reconstruct(acq)` returns one image per coil.

### Reconstructing undersampled data

`OCMR` `us_*` files, all of `CMRXRECON300`, and fastMRI test/prostate/breast are
**undersampled** — a direct recon aliases. Use CG-SENSE with coil sensitivity maps estimated
by ESPIRiT from the calibration region:

```julia
using MRITestData, Ristretto

entry = first(list_datasets(CMRXRECON300; offline = true, orientation = :short_axis))   # R ≈ 3, ships ACS
acq   = AcquisitionInfo(load_raw(entry))

# CMRxRecon-300 files carry the ACS lines, which `AcquisitionInfo` keeps next to the
# imaging k-space as `:calibration` extra profiles. Estimate the sensitivity maps from them.
acq = estimate_sensitivities(acq; method = ESPIRiT(; calib_size = 24), calibration = :extra_profiles)

img = reconstruct(acq, IterativeReconstruction(; maxit = 15))   # CG-SENSE: de-aliased, coil-combined
```

For a file without separate ACS profiles, leave out `calibration`: the maps are then estimated
from the fully sampled center of the imaging k-space.

Regularized reconstruction adds penalties to the same call, for example
`IterativeReconstruction(L1Wavelet(0.2f0), TotalVariation(0.1f0); maxit = 50)`; see the
[Ristretto documentation](https://hakkelt.github.io/Ristretto.jl/stable/).

### Other packages: MRIReco.jl and BART

[MRIReco.jl](https://github.com/MagneticResonanceImaging/MRIReco.jl) builds its own
`AcquisitionData` from the same raw data. Fully sampled data, direct reconstruction:

```julia
using MRITestData, MRIReco

entry = first(list_datasets(M4RAW; offline = true, split = :val))
acq   = AcquisitionData(load_raw(entry))

params = MRIReco.defaultRecoParams()
params[:reco] = "direct"
img = MRIReco.reconstruction(acq, params)   # AxisArray [x, y, z, echo, coil, repetition]
```

[BART](https://mrirecon.github.io/bart/) takes plain arrays.
[BartIO.jl](https://github.com/MagneticResonanceImaging/BartIO.jl) calls it from Julia and
ships the BART program for Linux and macOS. Undersampled data, one slice and frame:

```julia
using MRITestData, BartIO
using MRIBase: flag_is_set

entry = first(list_datasets(CMRXRECON300; offline = true, orientation = :short_axis))
raw   = load_raw(entry)

# k-space and calibration lines of the first slice and frame, as (x, y, z, coil) arrays
nx, ny, _ = raw.params["encodedSize"]
kspace = zeros(ComplexF32, nx, ny, 1, size(raw.profiles[1].data, 2))
calib  = zero(kspace)
for p in raw.profiles
    (p.head.idx.slice == 0 && p.head.idx.contrast == 0) || continue
    ky = p.head.idx.kspace_encode_step_1 + 1
    acs_only = flag_is_set(p, "ACQ_IS_PARALLEL_CALIBRATION")
    acs_only || (kspace[:, ky, 1, :] = p.data)
    (acs_only || flag_is_set(p, "ACQ_IS_PARALLEL_CALIBRATION_AND_IMAGING")) && (calib[:, ky, 1, :] = p.data)
end

maps = bart(1, "ecalib -m 1", calib)                 # ESPIRiT sensitivity maps
img  = bart(1, "pics -l2 -r 0.01", kspace, maps)     # regularized SENSE
```

### Method references

- **SENSE** — Pruessmann KP, Weiger M, Scheidegger MB, Boesiger P. *SENSE: Sensitivity
  encoding for fast MRI.* Magn Reson Med, 1999, 42(5): 952–962.
- **CG-SENSE (non-Cartesian, iterative)** — Pruessmann KP, Weiger M, Börnert P, Boesiger
  P. *Advances in sensitivity encoding with arbitrary k-space trajectories.* Magn Reson
  Med, 2001, 46(4): 638–651.
- **ESPIRiT** — Uecker M, Lai P, Murphy MJ, et al. *ESPIRiT — an eigenvalue approach to
  autocalibrating parallel MRI: Where SENSE meets GRAPPA.* Magn Reson Med, 2014, 71(3):
  990–1001.
- **Compressed sensing MRI** — Lustig M, Donoho D, Pauly JM. *Sparse MRI: The application
  of compressed sensing for rapid MR imaging.* Magn Reson Med, 2007, 58(6): 1182–1195.
- **MRIReco.jl** — Knopp T, Grosser M. *MRIReco.jl: An MRI reconstruction framework
  written in Julia.* Magn Reson Med, 2021, 86(3): 1633–1646.
- **BART** — Uecker M, Ong F, Tamir JI, et al. *Berkeley Advanced Reconstruction Toolbox.*
  Proc Intl Soc Mag Reson Med, 2015, 23: 2486.
- **ISMRMRD format** — Inati SJ, Naegele JD, Zwart NR, et al. *ISMRM Raw Data format:
  A proposed standard for MRI raw datasets.* Magn Reson Med, 2017, 77(1): 411–421.

### Verified across every source

`examples/reconstruct_all_types.jl` reconstructs a representative sample of each source
and modality. Coil-combined image sizes it gives (`dimnames(img) => size(img)`):

| Source / modality | Example image axes |
| --- | --- |
| CMRxRecon-300 Cine SAX | `x=512 y=162 z=6 contrast=24` — 6 slices × 24 frames |
| CMRxRecon-300 Cine LAX | `x=448 y=168 z=2 contrast=16` — 2 views × 16 frames |
| CMRxRecon-300 T1 / T2 map | `x=512 y=144 z=5 contrast=9` / `x=384 y=116 z=5 contrast=3` — contrast = weightings |
| CMRxRecon2024 Cine / Mapping | `x=416 y=168 contrast=12` / `x=384 y=116 z=5 contrast=3` |
| CMRxRecon2024 Aorta / Tagging / Flow2d | `x=416 y=168 z=2 contrast=12` / `x=448 y=180 z=3 contrast=12` / `x=384 y=144 z=2 contrast=12` |
| CMRxRecon2024 BlackBlood | `x=512 y=156 z=5` — single contrast (no temporal axis) |
| mridata.org (2-D FSE ankle) | `x=288 y=202 z=15 contrast=2` — 15 slices × 2 echoes |
| OCMR (cardiac cine) | `x=512 y=208 time=19` |
| USC Speech (spiral) | `x=84 y=84 repetition=8` — 8 of the frames |
| M4Raw | `x=256 y=256 z=18` |
| fastMRI Knee single-coil / multi-coil | `x=640 y=372 z=30` / `x=640 y=322 z=28` |
| fastMRI Brain | `x=640 y=320 z=16` |
| fastMRI Prostate T2 / diffusion | `x=640 y=642 z=30` / `x=200 y=150 z=30` — one of the 50 diffusion images; the diffusion EPI keeps ghosts without phase correction |

Some mridata.org files store k-space lines twice. `AcquisitionInfo` refuses them with an
`ArgumentError` naming the profiles; remove one copy from `raw.profiles` first.

#### Representative reconstructions

Coil-combined magnitude images, produced by
`docs/generate_recon_images.jl` (readout axis cropped to remove CMRxRecon's 2×
oversampling). They are pre-rendered and committed because reconstruction needs real
data downloads (a Synapse token and several GB).

CMRxRecon2024 — BlackBlood (dark-blood anatomical slices, blood pool nulled):

![CMRxRecon2024 BlackBlood](assets/recon/cmrxrecon2024_blackblood.png)

mridata.org — slices through a fully-sampled 3-D Cartesian volume:

![mridata.org 3-D volume](assets/recon/mridata_3d.png)

OCMR — a cardiac cine frame:

![OCMR cardiac cine](assets/recon/ocmr_cine.png)

**Why undersampled data needs parallel imaging.** CMRxRecon-300 acquires only about every
third k-space line (R ≈ 3). An inverse FFT of such data folds the image: the heart appears
several times along the phase-encode direction. This is expected and does not mean that the
file is damaged:

![CMRxRecon-300 cine slices, direct reconstruction: aliased](assets/recon/cmrxrecon300_cine_sax.png)

CG-SENSE with sensitivity maps from the ACS lines of the same file removes the aliasing:

![CMRxRecon-300 cine slices, CG-SENSE: no aliasing](assets/recon/cmrxrecon300_cine_sax_sense.png)

## Persistent settings

Tunables persisted across sessions via `LocalPreferences.toml`:

```julia
# Download location (required before any download; see above)
MRITestData.set_download_path!(:cache)         # or a directory path
MRITestData.get_download_path()

# Terms-of-use notice
MRITestData.dismiss_terms_notice!()   # suppress startup warning (after reviewing terms)
MRITestData.enable_terms_notice!()

# Parallel download chunks (default 4; 1 disables) and the minimum size for chunking
MRITestData.set_chunk_size!(8)
MRITestData.set_min_file_size!(4 * 1024 * 1024)

# Dataset-index TTL in days (default 30)
MRITestData.set_refresh_period!(7)

# Synapse token (CMRxRecon2024 and CMRxRecon-300)
MRITestData.set_synapse_token!("your-synapse-pat")

# fastMRI signed URLs (paste the full email body or curl-command block)
MRITestData.set_fastmri_urls!(email_text)
MRITestData.fastmri_url_expires()
```

See [FAQ & troubleshooting](@ref) for credential setup and common errors.
