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

[`find_datasets`](@ref) searches all sources, or those given by `source`. Names of sources are in
[`list_sources`](@ref)`()`, with the address of their terms of use. The result is a
`Vector` of [`DatasetEntry`](@ref).

```julia
using MRITestData

list_sources()                                    # every supported source
find_datasets(source = :ocmr, fully_sampled = true)
find_datasets(source = :mridata, anatomy = :knee, field_strength = 3.0)
```

### Filters

A filter is the name of a [`DatasetEntry`](@ref) field with a value, a collection of values, or a
function of the value, which is not called for unknown values:

```julia
find_datasets(source = :mridata, receiver_channels = >=(8))
find_datasets(source = (:ocmr, :m4raw), field_strength = (0.3, 1.5))
```

A name that is neither a field nor an `extra` key of the selected sources is an error, and so is a
value that the field cannot have, such as `anatomy = :kne`. `allowed_values(:anatomy)` lists the
valid ones, see [`allowed_values`](@ref).

Field names, value vocabularies and units follow the **DICOM** standard wherever DICOM
has an attribute for the concept (`anatomy` is Body Part Examined, `contrast` is
Acquisition Contrast, …); the fields with no DICOM equivalent are documented
extensions. See [Taxonomy](@ref).

Many fields are optional, and `nothing` is their honest value when a source records
none. `nothing` is therefore a **value to match**, not a wildcard — use it to find
entries where something is unknown. To not filter on a field, omit the keyword or pass
`missing`:

```julia
find_datasets(source = :fastmri, receiver_channels = nothing)   # channel count not recorded
find_datasets(source = :ocmr, fully_sampled = nothing)          # sampling status unknown
find_datasets(source = :mridata, vendor = missing)               # no filter — same as omitting it
```

### Free text and `extra` keys

`text` finds a string (upper and lower case are the same) or a `Regex` in the name, the id and the
values of `extra`. Metadata that only some sources have is in `extra`, and its keys are filters too:

```julia
find_datasets(text = "prisma")
find_datasets(source = :ocmr, slice_mode = "stack")
```

The keys of a source and their meaning are in the field `extra` of its [`Source`](@ref). A key that
an entry does not have reads as `nothing`.

### As a table

The result is a table for every package that supports
[Tables.jl](https://github.com/JuliaData/Tables.jl):

```julia
using DataFrames
df = DataFrame(find_datasets(anatomy = :knee))
```

### Compound conditions

`filter` combines conditions in any way:

```julia
filter(e -> e.anatomy === :knee || e.fully_sampled === true, find_datasets(source = (:mridata, :fastmri)))
```

The [Interactive browser](@ref) has a query language for the same purpose.

## The dataset index

The package ships with the tables of all sources, so discovery works without a network. The
tables of `:mridata` and `:ocmr` are also updated between package releases. The latest
version is fetched on first use and again once older than
30 days. If that fails, the package warns and
uses the copy fetched earlier or the one that it ships with.

```julia
refresh_index(:ocmr)     # fetch the latest table now
refresh_index()                # every source
index_age_days(:ocmr)    # nothing if never fetched (shipped table in use)

find_datasets(source = :ocmr, offline = true)   # skip the network entirely
```

## Downloading and caching

### Choosing where downloads go

Nothing is downloaded until you configure a destination once:

```julia
MRITestData.set_download_path!("/data/mri")   # download into this directory
MRITestData.set_download_path!(:cache)        # …or the per-package Scratch cache
MRITestData.set_download_path!(nothing)       # forget it: downloads are refused again
```

Until then nothing is downloaded: [`download_original`](@ref), and [`ismrmrd_file`](@ref) and
[`load_ismrmrd`](@ref) of an entry, throw.

The directory has two folders. `original/<source>/` holds the files as the providers serve them,
which the package never modifies, and `ismrmrd/v<N>/<source>/` the ISMRMRD files made from them,
where `N` changes when the conversion does. Either can be deleted to save space: a dataset whose
ISMRMRD file exists is loaded without its original.

```julia
entry = first(find_datasets(source = :ocmr, fully_sampled = true))
path  = ismrmrd_file(entry)           # an ISMRMRD file of any dataset
path  = download_original(entry)      # the file as the provider serves it
```

Downloads stream to a temporary `.part` file and are renamed atomically on success, so
an interrupted transfer leaves no incomplete file. A `ProgressMeter` bar is shown by
default (`progress = false` to opt out). A `max_bytes` guard prevents accidentally
pulling a very large file:

```julia
download_original(entry; progress = false, max_bytes = 2_000_000_000)
```

Pass `path` for a one-off destination without changing the default (this also works
before any default is configured):

```julia
download_original(entry; path = "/tmp/mri")   # -> /tmp/mri/<id>.h5
```

For archive-backed sources this fetches **only the requested file's bytes** via HTTP
range requests — see [Internals: random-access extraction](@ref) and the
[disk-footprint reference](@ref "Disk-footprint reference").

Cache management:

```julia
cache_path(entry); is_cached(entry)
clear_cache()                       # all sources
clear_cache(; source = :ocmr) # one source
```

## Loading the raw data

[`load_ismrmrd`](@ref) accepts an ISMRMRD file **path** *or* a
[`DatasetEntry`](@ref) directly (downloaded and cached on first
use) and always returns a
[`RawAcquisitionData`](https://magneticresonanceimaging.github.io/MRIReco.jl/latest/acquisitionData/#Raw-Data):

```julia
raw = load_ismrmrd(entry)        # profiles + parsed XML header
```

See [What `load_ismrmrd` returns](@ref) for the structure and the axis conventions. This
works uniformly for every source: ISMRMRD sources load directly; `.mat` and
fastMRI-layout sources are converted to a cached ISMRMRD file transparently.

### Per-source notes

| Source | Native format | On load | Reconstruct with |
|---|---|---|---|
| `:mridata` | ISMRMRD `.h5` | direct | direct FFT |
| `:ocmr` | ISMRMRD `.h5` | direct | direct FFT (`fs_*`) / CG-SENSE (`us_*`) |
| `:cmrxrecon2024` | MATLAB v7.3 `.mat` | → cached Cartesian ISMRMRD | direct FFT (fully sampled) |
| `:cmrxrecon300` | MATLAB v7.3 `.mat` (`Recon_ks` + `Calib`) | → cached ISMRMRD, marked **undersampled**, ACS lines included | **CG-SENSE** with the ACS |
| `:usc_speech` | MRD/ISMRMRD `.h5` (spiral + trajectory + DCF) | direct, **non-Cartesian** | non-Cartesian (NUFFT + DCF) |
| `:m4raw` | fastMRI HDF5 | → cached Cartesian ISMRMRD (all-true mask) | direct FFT |
| `:fastmri` | fastMRI HDF5 | → cached ISMRMRD; train/val and `multicoil_test_full` fully sampled, other test files masked | direct FFT / CG-SENSE (test, prostate, breast) |

- **CMRxRecon coils.** CMRxRecon2024 is SVD-compressed to 10 virtual channels
  (`entry.coil_data == :derived`; physical count in `entry.extra["multi_coil_elements"]`).
  CMRxRecon-300 keeps its 30 physical channels.
- **CMRxRecon-300 FOV.** Not shipped upstream; a placeholder (matrix size in mm) is written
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
Register them all at once with [`set_fastmri_urls!`](@ref MRITestData.set_fastmri_urls!) — pass the whole email body
or just the `curl` block:

```julia
using MRITestData

MRITestData.set_fastmri_urls!(read("fastmri_email.txt", String))
MRITestData.fastmri_url_expires()    # DateTime UTC, or nothing if not stored

entries = find_datasets(source = :fastmri, offline = true, anatomy = :knee)
raw     = load_ismrmrd(first(entries))
```

When credentials expire, request new links and
call `set_fastmri_urls!` again.

## Reconstruction with Ristretto

MRITestData yields a `RawAcquisitionData` and stops there. Reconstruction is
left to a dedicated package such as
[Ristretto.jl](https://github.com/hakkelt/Ristretto.jl) (Julia 1.11 or later): convert to an
`AcquisitionInfo` and reconstruct.

### Fully-sampled data → direct reconstruction

```julia
using MRITestData, Ristretto

entry = first(find_datasets(source = :ocmr, fully_sampled = true))
acq   = AcquisitionInfo(load_ismrmrd(entry))

img = reconstruct(acq, DirectReconstruction(; coil_combination = RootSumSquares()))
```

The image has named axes: `:x`, `:y` (and `:z`), then one for each encoding counter that
varies in the file, such as `:time` for cine phases or `:contrast` for the frames and
weightings of a CMRxRecon file. `dimnames(img)` lists them, `img[time = 1]` selects along one,
and `unname(img)` returns the plain array. Without `coil_combination` and without
sensitivity maps, `reconstruct(acq)` returns one image per coil.

### Reconstructing undersampled data

`OCMR` `us_*` files, all of `:cmrxrecon300`, and fastMRI test/prostate/breast are
**undersampled** — a direct recon aliases. Use CG-SENSE with coil sensitivity maps estimated
by ESPIRiT from the calibration region:

```julia
using MRITestData, Ristretto

entry = first(find_datasets(source = :cmrxrecon300, offline = true, orientation = :short_axis))   # R ≈ 3, ships ACS
acq   = AcquisitionInfo(load_ismrmrd(entry))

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

entry = first(find_datasets(source = :m4raw, offline = true, split = :val))
acq   = AcquisitionData(load_ismrmrd(entry))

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

entry = first(find_datasets(source = :cmrxrecon300, offline = true, orientation = :short_axis))
raw   = load_ismrmrd(entry)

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

## Settings

Settings are kept for all later sessions of the user, whatever project is active, in
`~/.config/MRITestData/settings.toml` (or below `$XDG_CONFIG_HOME`), which only the user can read:

```julia
MRITestData.set_download_path!(:cache)               # or a directory
MRITestData.set_synapse_token!("your-synapse-pat")   # CMRxRecon2024 and CMRxRecon-300
MRITestData.set_fastmri_urls!(email_text)            # the whole access email of fastMRI
MRITestData.dismiss_terms_notice!()                  # after reading the terms
```

Environment variables take precedence, for example on a CI server:

| Variable | Value |
|---|---|
| `MRITESTDATA_DOWNLOAD_PATH` | a directory, or `cache` |
| `SYNAPSE_AUTH_TOKEN` | the Synapse token |
| `MRITESTDATA_FASTMRI_EMAIL` | path of a text file with the access email |

See [FAQ & troubleshooting](@ref) for credential setup and common errors.
