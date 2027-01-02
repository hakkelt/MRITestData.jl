# Guidance for agents working on MRITestData.jl

MRITestData.jl provides easy **query and download** access to free, open-access MRI
k-space datasets (mridata.org and OCMR) and loads them into MRI reconstruction
packages. It exists to feed *real* scanner data into reconstruction code that would
otherwise only be tested on synthetic phantoms.

## Commit Rules

- **Commit Message Formatting**: Follow the "Conventional Commits" format with the structure `type(scope): subject` and a detailed description (including performance numbers or context) separated by a blank line. For simple commits affecting only a couple lines, a detailed description is optional. Always append co-author line referencing yourself.
- **Committing Changes**: ONLY commit code upon explicit instruction from the user.

## Skills (`.agents/skills/`)

Vendor-neutral skills. **Load the matching skill** from `.agents/skills/` that matches the task and open only the
reference file it points you to.

| Skill | Use when |
|---|---|
| `julia-perf` | Diagnosing slow code, reducing allocations, fixing type instabilities. |
| `julia-bench` | Writing/running benchmarks, comparing revisions, benchmark CI. |
| `julia-jet` | Running JET inference/type analysis on the package. |
| `julia-package-dev` | Environments, dependencies, extensions, multi-package workspace. |
| `julia-docs` | Documenter.jl site, docstrings, doctests, citations. |

These cover the generic patterns (type stability, `@inbounds`, column-major
loops, `$`-interpolation in benchmarks, test-only deps in `test/Project.toml`,
the `[workspace] projects = ["test"]` layout, never editing `Manifest.toml`,
`JULIA_PKG_SERVER_REGISTRY_PREFERENCE=eager`, etc.). Don't duplicate them here.

## Architecture (read this first)

- **Catalog** (`src/catalog/`): `DatasetEntry`, `find_datasets`, `dataset`. A source is a `Symbol`, with a
  `Source` record in `sources.jl`. The package reads one table per source, `data/<source>.tsv`, all
  in the format of `table.jl`. How the metadata of a provider becomes entries is in
  `scripts/catalogs/<source>.jl`, outside of the package: after changing a rule or a map in
  `scripts/maps/`, run `scripts/build_catalogs.jl` (a test compares its output with `data/`).
- **Catalog updates** (`catalog_update.jl`): the tables of sources with `updated = true` (OCMR, mridata.org) are
  also published between releases on the `catalog` branch by `.github/workflows/catalog.yml`, which
  runs `scripts/update_catalogs.jl` (the mridata.org scraper; no JSON API exists). The package
  fetches them into the download directory on first use, after `CATALOG_TTL_DAYS` (default 30), and on
  `refresh_catalog`. Any failure falls back to the copy fetched before, then to `data/`. The package
  itself does not contact the providers for metadata. Unknown columns of a table are ignored; other
  format changes need a new `_CATALOG_FORMAT`, because released versions keep reading the old folder.
- **Download/cache** (`src/download/`): `download_original` stores the provider's
  file in `original/<source>/`, which nothing may modify, with `.part`→atomic-rename and a `ProgressMeter` bar (opt out with `progress=false`).
  `entry.location` (`FileLocation`) states how the address leads to a URL (`access`) and how the
  file is packed there (`packing`). `ArchiveReader` (`reader.jl`) reads byte ranges for every kind
  of access and has the only retry rule; `_extract` (`extract.jl`) unpacks ZIP, `.tar.gz` and
  `.tar.xz` members from a `read_range` function, without networking. `.tar.gz` members need a
  **zran** checkpoint index (`src/util/zran.jl`: libz `ccall` wrappers + 32 KiB dictionary +
  `inflatePrime` bit offset). Maps and indexes are built offline by maintainer scripts
  (`scripts/`) and committed to `scripts/maps/` and `data/`, except the zran indexes, which are lazy
  artifacts (`Artifacts.toml`, `scripts/pack_indexes.jl`). mridata.org counts every request to its download address,
  so nothing may request it more than once per download.
- **Load** (`src/load/`): `ismrmrd_file` returns the path of an ISMRMRD file for any entry:
  the original if it is good, else one made by `_convert(Val(source), …)` or `_repair` in
  `ismrmrd/v<_ISMRMRD_VERSION>/<source>/` (increase the version when their output changes).
  `load_ismrmrd` reads it, or any ISMRMRD path, into an `MRIBase.RawAcquisitionData`. `load_mat` exposes the raw CMRxRecon `.mat`
  arrays. Both CMRxRecon sources are converted to cached Cartesian ISMRMRD by
  `cmrxrecon_ismrmrd.jl` (`_cmrxrecon_to_ismrmrd`); CMRxRecon-300 is
  undersampled, and its mask is read from the zeros in the data (`_cmrxrecon_sampling_mask`). The package deliberately does **not** build an acquisition object or expose an
  `acq_spec`/reconstruction API — reconstruction is left to the caller (hand the raw
  data to Ristretto.jl's `AcquisitionInfo`; see `docs/src/usage.md`).
- **Settings** (`src/settings.jl`): download path, Synapse token, fastMRI links and the
  sources whose terms of use were shown, in `~/.config/MRITestData/settings.toml` (mode 600).
  Environment variables take precedence. Tests set `XDG_CONFIG_HOME` to a temporary directory.
- **Browser** (`MRITestDataTUI/`): a package of its own in this repository, with the terminal
  browser built on Tachikoma.jl's `PagedDataTable`, its query language (`query_language.jl`), and the
  app `mridata-browser`, whose `julia_flags` minimize the compile time at launch. It uses only public
  names of MRITestData. Its `Project.toml` must not have `[sources]`: a relative path there breaks
  `Pkg.Apps.add`, and the workspace already leads to the MRITestData of the repository. CMRxRecon downloads prompt for a Synapse token if none is set.

## Commands

- **Instantiate**: `julia --project=. -e 'using Pkg; Pkg.instantiate()'`
- **Run tests** (offline; default): `julia --project=test test/runtests.jl`
- **Run the tests of the browser**: `julia --project=MRITestDataTUI/test MRITestDataTUI/test/runtests.jl`
- **Run a subset** (by tag or exact name):
  `julia --project=test test/runtests.jl ":quality"`
  `julia --project=test test/runtests.jl "OCMR: refresh catalog + download + load"`
- **Run network tests** (live downloads): `MRITESTDATA_NETWORK_TESTS=true julia --project=test test/runtests.jl`
- **Format with Runic** (required before finishing):
  `runic --inplace .`

## Tests use the TestItems framework

- `test/runtests.jl` uses `TestItemRunner.@run_package_tests` with a tag filter.
- Each test is an `@testitem "…" tags=[…] begin … end`; shared fixtures live in a
  `@testmodule Fixtures begin … end` referenced via `setup=[Fixtures]`.
- **Subset filter** (ARGS): pass one comma-separated string of tags (`:tag`) and/or
  exact test names; this overrides the default gating, so `:network` is included if
  explicitly named.
- **Tag scheme** (mind these when adding tests):
  - default (no special tag): offline unit tests — catalog, cache, load, Aqua, JET.
  - `:quality` — Aqua + JET static analysis.
  - `:network` — **opt-in** live downloads (mridata.org / OCMR / Synapse); only run when
    `MRITESTDATA_NETWORK_TESTS=true` or explicitly named in the ARGS filter. CMRxRecon
    network tests need a Synapse token (`set_synapse_token!` or `SYNAPSE_AUTH_TOKEN`).
- Aqua and JET tests must stay **offline** (use `offline=true` on catalog calls).
- Never commit binary `.h5` fixtures — tests synthesize tiny ISMRMRD files on the fly.

### Opt-in network tests (live downloads)

```sh
MRITESTDATA_NETWORK_TESTS=true \
  /scratch/c_mrrecon/julia/juliaup/julia-1.12.6+0.x64.linux.gnu/bin/julia \
  --project=test test/runtests.jl
```

Or use the ARGS filter to run only the network tests:

```sh
/scratch/c_mrrecon/julia/juliaup/julia-1.12.6+0.x64.linux.gnu/bin/julia \
  --project=test test/runtests.jl ":network"
```

CMRxRecon network tests additionally need a Synapse token — set it once with
`MRITestData.set_synapse_token!(token)` or export `SYNAPSE_AUTH_TOKEN`.

## Legal note (important)

This package's MIT license covers **its code only**. Downloaded **data is governed by
each provider's own license/terms** (mridata.org per-dataset terms; OCMR's data-use
terms + required citation of the OCMR paper). When touching docs or the README, keep
the licensing/attribution section accurate — see `docs/src/legal.md`. The package
facilitates access; it grants no rights to the data.

## Conventions

- Julia naming: `lower_snake_case` functions, `CamelCase` types. Type-stable code.
- Comment only when the code isn't self-evident.
- Keep network failure non-fatal where a fallback exists (`@warn`, don't throw).
- mridata.org URLs use `http://` (port 80).
- OCMR files with cardiac ECG headers: the `<waveformInformation>` blocks are left out of
  the header (`_repair`; workaround for a MRIFiles bug
  where `<waveformName>` is parsed as `Float64` instead of `String`).
- USC Speech files record no dwell time (`sample_time_us = 0` in every profile), which
  makes `MRIBase.trajectory` throw `ArgumentError: range step cannot be zero` because it
  builds the sample times as `0:dt:(nsamples - 1) * dt`. `_dwell_times`
  (`load/ismrmrd.jl`) recovers it from the sequence's `trajectoryDescription`, whose
  `readTime_ns`/`simplingTime_ns` are microseconds in spite of the suffix.
- Update docstrings and `docs/` when changing public API; `checkdocs=:public` is on.
