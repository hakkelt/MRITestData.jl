# Tutorial

A complete, copy-pasteable walk-through: from a cold Julia session to a reconstructed
cardiac image. It uses **OCMR** because it is the smallest source and needs **no
account or token** — every file is a direct HTTP download of a few tens of MB.

If a term is unfamiliar, see [Concepts & data model](@ref) and the [Glossary](@ref).

## 1. Install

```julia
using Pkg
Pkg.add("MRITestData")
```

`MRITestData` pulls in `MRIFiles` (and HDF5) but **no** reconstruction
package. For the reconstruction step below you also need:

```julia
Pkg.add("Ristretto")        # needs Julia 1.11 or later
```

## 2. Find a dataset

```julia
using MRITestData

# Every source:
[s.name for s in list_sources()]
# [:mridata, :ocmr, :cmrxrecon2024, :cmrxrecon300, :usc_speech, :m4raw, :fastmri]

# Fully-sampled OCMR cine acquisitions at 1.5 T:
entries = find_datasets(source = :ocmr, fully_sampled = true, field_strength = 1.5)
entry   = first(entries)
```

`entry` is a [`DatasetEntry`](@ref). Inspect it:

```julia
julia> entry.id
"fs_0001_1_5T"

julia> entry.anatomy, entry.orientation, entry.field_strength
(:heart, :short_axis, 1.5)

julia> entry.receiver_channels        # nothing — OCMR doesn't publish coil counts;
nothing                               #   it's inside the file, known after load_ismrmrd

julia> entry.scanner_model
"MAGNETOM Avanto"
```

Filters accept a scalar (`==`), a tuple/vector (membership) or a function:

```julia
find_datasets(source = :ocmr, field_strength = (1.5, 3.0))
find_datasets(source = :ocmr, num_slices = >(1))
```

See [Discovering datasets](@ref) for free-text search and filters on `extra` keys.

## 3. Download

Pick a download destination once — it is persisted across sessions, and nothing
downloads until it is set:

```julia
MRITestData.set_download_path!(:cache)          # the per-package Scratch cache
# MRITestData.set_download_path!("/data/mri")   # …or a directory of your choice
```

```julia
path = download_original(entry)
# progress bar …
# "/…/scratchspaces/…/ocmr/fs_0001_1_5T.h5"
```

The file lands in the configured location and is **not re-downloaded** next time.
Transfers stream to a `.part` file and are renamed atomically, so an interrupted
download leaves no incomplete file. `is_cached(entry)` tells whether
it is there, `cache_path(entry)` where, and `clear_cache(entry)` deletes it.

You can skip this step — [`load_ismrmrd`](@ref) downloads on demand.

## 4. Load the raw data

```julia
raw = load_ismrmrd(entry)          # or load_ismrmrd(path)
```

`raw` is a
[`RawAcquisitionData`](https://magneticresonanceimaging.github.io/MRIReco.jl/latest/acquisitionData/#Raw-Data):

```julia
julia> length(raw.profiles)               # readout lines
3952

julia> size(raw.profiles[1].data)         # samples × channels
(404, 15)                                  # 15-channel coil array

julia> raw.params["encodedSize"]
3-element Vector{Int64}: [512, 208, 1]

julia> raw.params["trajectory"]
"cartesian"
```

See [What `load_ismrmrd` returns](@ref) for the full structure. The cine frames of this
file are on the ISMRMRD **phase** counter.

## 5. Reconstruct (fully sampled → direct)

`MRITestData` stops at raw data. Hand it to [Ristretto.jl](https://github.com/hakkelt/Ristretto.jl):

```julia
using Ristretto

acq = AcquisitionInfo(raw)

# Inverse FFT, then root-sum-of-squares over the coils — correct for fully-sampled data
img = reconstruct(acq, DirectReconstruction(; coil_combination = RootSumSquares()))

julia> dimnames(img), size(img)
((:x, :y, :time), (512, 208, 19))           # 19 cine frames
```

View the first frame:

```julia
mag = abs.(unname(img))[:, :, 1]

# (optional) drop the 2× readout oversampling
mag = mag[(size(mag, 1) ÷ 4 + 1):(3 * size(mag, 1) ÷ 4), :]

using PNGFiles
PNGFiles.save("ocmr_frame01.png", permutedims(mag ./ maximum(mag)))
```

That is a clean cardiac cine frame:

![OCMR cardiac cine](assets/recon/ocmr_cine.png)

## 6. Reconstruct undersampled data (parallel imaging)

`OCMR`'s `us_*` files, all of `:cmrxrecon300`, and fastMRI test/prostate/breast are
**undersampled** — a direct recon aliases. Use CG-SENSE with coil
sensitivity maps from an ESPIRiT calibration. Full runnable example:
[Reconstructing undersampled data](@ref).

```julia
using MRITestData, Ristretto

entry = first(find_datasets(source = :cmrxrecon300, offline = true, orientation = :short_axis))   # R ≈ 3, ships ACS
acq   = AcquisitionInfo(load_ismrmrd(entry))

# CMRxRecon-300 files carry the ACS lines, which `AcquisitionInfo` keeps next to the
# imaging k-space as `:calibration` extra profiles. Estimate the sensitivity maps from them.
acq = estimate_sensitivities(acq; method = ESPIRiT(; calib_size = 24), calibration = :extra_profiles)

img = reconstruct(acq, IterativeReconstruction(; maxit = 15))   # CG-SENSE: de-aliased, coil-combined
```

![CMRxRecon-300 cine slices reconstructed by CG-SENSE](assets/recon/cmrxrecon300_cine_sax_sense.png)

## Next steps

- [Usage](@ref) — filtering, catalog updates, caching.
- [Interactive browser](@ref) — find and download datasets in the terminal.
- [Dataset contents](@ref) — exactly what each of the seven sources contains.
- [Reconstruction with Ristretto](@ref) — every source and modality, with example
  output dimensions and the reconstruction-method references.
- [FAQ & troubleshooting](@ref) — Synapse tokens, fastMRI credentials, disk footprint,
  network failures.
