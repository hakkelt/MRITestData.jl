# MRITestData Examples

## `reconstruct_all_types.jl`

Validates the full `load_raw` → `AcquisitionInfo` → `reconstruct` pipeline across every
supported data source, then exports representative slices as PNGs under `examples/results/`.

### Prerequisites

The `examples/` folder ships its own `Project.toml` that includes Ristretto and PNGFiles alongside
MRITestData itself. It needs Julia 1.11 or later. Instantiate it once, then run the script:

```sh
julia --project=examples -e 'using Pkg; Pkg.instantiate()'
julia --project=examples examples/reconstruct_all_types.jl
```

### Source-specific setup

| Source | Required |
|---|---|
| CMRxRecon-300 | Synapse token (`set_synapse_token!` or `SYNAPSE_AUTH_TOKEN`) + committed `data/cmrxrecon300_*` artifacts (run `scripts/index_cmrxrecon300.jl` once) |
| CMRxRecon2024 | Same Synapse token |
| fastMRI | Signed URLs (`set_fastmri_urls!(email_text)`) + populated `data/fastmri_map.csv` (run `scripts/index_fastmri.jl` / `scripts/index_fastmri_gz.jl` once) |
| mridata.org | Network access (public) |
| OCMR | Network access (public) |
| USC Speech | Network access (public figshare) |
| M4Raw | Network access (public Zenodo) |

Sources without setup simply produce no candidates — the script skips them silently.

### Download cache

Downloads are cached under `examples/cache/` (gitignored) so re-runs are fast. Override
the cache location with `RECON_CACHE`:

```sh
RECON_CACHE=/data/mri_cache julia --project=... examples/reconstruct_all_types.jl
```

### Optional CLI filter

Pass a single filter string to reconstruct only matching candidates. The filter is matched
case-insensitively against the label, source name and entry id (separators ignored):

```sh
# Only CMRxRecon-300 entries
julia ... examples/reconstruct_all_types.jl cmrxrecon-300

# Only USC Speech entries
julia ... examples/reconstruct_all_types.jl usc

# One specific USC file
julia ... examples/reconstruct_all_types.jl sub001/2drt

# Only fastMRI prostate
julia ... examples/reconstruct_all_types.jl "prostate"

# Only OCMR
julia ... examples/reconstruct_all_types.jl ocmr
```

With no argument, every available candidate is reconstructed (sources without data simply
contribute zero candidates).

### Output

PNG files are written to `examples/results/` (gitignored), named
`<source_slug>_frame<NN>.png`. Fully-sampled data is reconstructed with the direct
method (inverse FFT or gridding) and a root-sum-of-squares over the coils; undersampled data (CMRxRecon-300, R≈3) uses SENSE with ESPIRiT coil
sensitivities estimated from embedded ACS lines.

### Example output (abbreviated)

```
=== Ristretto reconstruction across data types ===
results → /path/to/examples/results
CMRxRecon300 Cine SAX              OK   x=512 y=162 z=6 contrast=24              profiles=9300   pngs=3
CMRxRecon300 T2 map                OK   x=384 y=116 z=5 contrast=3               profiles=825    pngs=4
CMRxRecon2024 Cine                 OK   x=416 y=168 contrast=12                  profiles=2016   pngs=4
mridata.org (2-D FSE ankle)        OK   x=288 y=202 z=15 contrast=2              profiles=6060   pngs=4
OCMR (cardiac cine)                OK   x=512 y=208 time=19                      profiles=3952   pngs=4
USC Speech 09_northwind1_r1        OK   x=84 y=84 repetition=8                   profiles=104    pngs=4
M4Raw T1                           OK   x=256 y=256 z=18                         profiles=4608   pngs=4
fastMRI Brain multicoil            OK   x=640 y=320 z=16                         profiles=5120   pngs=4
...
```
