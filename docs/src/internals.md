# Internals & maintainer notes

Nothing on this page is needed to *use* the package — [`load_ismrmrd`](@ref) hides all of
it. It documents how archive-backed sources are fetched without downloading the whole
archive, the maintainer scripts that build the committed index artifacts, and the design
rationale behind the DICOM-anchored taxonomy.

## Taxonomy design principles

This section is the internal companion to [Taxonomy](@ref): that page is the
*reference* (what each field means, the DICOM mapping, the extension list, the
external sources cited). This section only covers what that page doesn't: the rules to
follow when extending the taxonomy (new source, new field, new vocabulary value).

### Field tiers

Deciding where a new piece of source metadata goes: DICOM-anchored and present across
most/all sources → core field. DICOM-anchored but source-specific → `extra`
(the `Source` record describes its keys). Purely about where the bytes live →
`location`, a `FileLocation`, which is never searched or displayed.

### When to add an extension

A field becomes a documented extension only when DICOM genuinely has no attribute for
the concept — not when the mapping is merely inconvenient. Check the standard first
(DICOM PS3.3, PS3.16 Annex L for body parts) before concluding there's no anchor.

Each extension needs a one-line justification in the extension list of [Taxonomy](@ref).

Promoting an extension's local `Symbol` vocabulary to a real coding system later (e.g.
`orientation` to SNOMED View Code Sequence terms) is a separate, deliberate change, not
something to do opportunistically while adding a source.

### Controlled vocabularies

Every `Symbol`-typed core field is validated against a fixed tuple in
`src/catalog/taxonomy.jl` (`CONTRASTS`, `TRAJECTORIES`, `ANATOMIES`, etc.) by
`DatasetEntry`'s inner constructor. A typo in a committed map fails at parse time
instead of producing an entry that queries can never match. When adding a value to a
vocabulary: for the DICOM-defined ones, add only terms the standard actually defines
(lowercased, not abbreviated); for the extension ones (`SPLITS`, `COHORTS`,
`UNDERSAMPLING_PATTERNS`, `ORIENTATIONS`), add a value only when a source actually
needs it, with the same one-line-justification bar as a new extension field.

`sequence` deliberately stays a free-text `String`, spelled out in full, rather than a
controlled vocabulary — pulse sequence names vary too much across vendors and papers to
enumerate without losing information.

### Provenance confidence when deriving per-source values

When a rule of a source (`scripts/catalogs/*.jl`) sets a field from something that
isn't a 1:1 column copy, tag the source of that fact in the comment: **map** (already
present in a column of `scripts/maps/*.csv`), **pub** (stated in the dataset's own
publication — cite author, year, and ideally a quoted phrase), or **protocol** (fixed by
the acquisition protocol for the entire source, not per-row data).

A `pub`-sourced value that isn't fully settled (ambiguous in the paper, or inferred
rather than stated) gets a footnote in the parser comment saying so — don't present an
inference as a documented fact. A field is `nothing` when the source
does not say.

### Adding a new dataset source

1. Write the per-source catalog parser (`src/catalog/<source>_catalog.jl`) directly
   against the field tiers above — no separate design phase needed, the taxonomy
   already exists.
2. Reuse an existing DICOM-anchored field or `extra` key before adding a new one; check
   [Taxonomy](@ref)'s tables first.
3. If the source needs a genuinely new extension or vocabulary value, follow the rules
   above.
4. Add the source's protocol facts to [Taxonomy](@ref)'s external-references list with
   a citation, and extend `test/test_catalog.jl`'s vocabulary-membership checks and
   `test/test_taxonomy.jl`'s DICOM-coverage check to cover the new source.
5. Update `docs/src/datasets.md` with the new source's per-field table.

## Internals: random-access extraction

Only `:mridata` and `:ocmr` serve every dataset as a file of its own. In every other source
a dataset is a small file inside a very large archive, and the package transfers only the bytes
of that file with HTTP range requests.

`entry.location` is a `FileLocation` (`src/download/location.jl`). It states two things that are
independent of each other, so a new source usually needs no new download code:

- `access`: how the address leads to a URL that serves byte ranges. `ArchiveReader`
  (`src/download/reader.jl`) resolves the URL, joins ranges that cross the parts of a split
  archive, and repeats failed requests.
- `packing`: how the file is stored in the archive. `_extract` (`src/download/extract.jl`) writes
  the file to an `IO`. It gets the bytes of the archive from a function
  `read_range(first_byte, last_byte)` and does no networking of its own.

| Source | `access` | `packing` |
|---|---|---|
| OCMR | `PUBLIC_URL` | `WHOLE_FILE` |
| mridata.org | `REDIRECTING_URL` (S3) | `WHOLE_FILE` |
| USC Speech | `REDIRECTING_URL` (figshare, valid for about 10 s) | `ZIP_MEMBER` |
| M4Raw | `REDIRECTING_URL` (Zenodo) | `ZIP_MEMBER` |
| CMRxRecon2024 | `SYNAPSE_PARTS` (4 GiB parts) | `ZIP_MEMBER` |
| CMRxRecon-300 | `SYNAPSE_PARTS` (16 GiB parts) | `TARGZ_MEMBER` |
| fastMRI prostate, breast | `SIGNED_URL` | `TARGZ_MEMBER` |
| fastMRI knee, brain | `SIGNED_URL` | `TARXZ_MEMBER` |

mridata.org counts every request to its download address. The address is resolved once per
download, and all ranges are read from the S3 address behind it.

### Failed requests

| Answer | Reaction |
|---|---|
| 429, 5xx, or a connection that breaks off | wait 0.5 s, 1 s, 2 s, … and repeat, at most 8 requests |
| 403 from Synapse | the same, because its storage rejects a fraction of valid requests; every second failure also asks for a new URL, since the old one may have expired |
| 403, 410 behind a redirect | ask for a new URL at once |
| anything else | error |

### ZIP archives

The maps hold the offset and size of every member, taken from the central directory of the
archive. The data of a member is either stored as it is or a DEFLATE stream of its own.

### gzip: `.tar.gz`

A `.tar.gz` is one gzip stream and cannot be read from the middle. The package ships a **zran**
(zlib random access) index instead. It has a checkpoint at the DEFLATE block boundary in front of
each member: a 32 KiB dictionary and a bit offset. `src/util/zran.jl` starts a decoder from the
nearest checkpoint and decompresses up to the end of the member.

- CMRxRecon-300: `cmrxrecon300_<set>.bin.gz` in the artifact `cmrxrecon300_indexes`
- fastMRI prostate and breast: `<archive_stem>.bin.gz` in the artifact `fastmri_indexes`

The artifacts are downloaded from a GitHub release on first use. `scripts/pack_indexes.jl` makes them.

### xz: `.tar.xz`

An `.xz` file is a sequence of blocks that are compressed on their own, with a list of the blocks
at its end. The package reads the list and then only the blocks that the member overlaps.

## The `.mat` → ISMRMRD conversion

`:cmrxrecon2024`, `:cmrxrecon300`, `:m4raw` and `:fastmri` are not ISMRMRD. On first load
`_cmrxrecon_to_ismrmrd` (`src/load/cmrxrecon_ismrmrd.jl`) builds a valid Cartesian
ISMRMRD file and caches it next to the raw download:

- one profile per phase-encode line, temporal/parametric frames → ISMRMRD contrasts;
- CMRxRecon-300 and fastMRI (non-fully-sampled) read the true acquired-line pattern from
  the k-space zero-fill and mark the acquisition undersampled;
- CMRxRecon-300 ACS lines are written into the same file. When the `Calib` lines equal
  imaging lines at one phase-encode offset (`_cmrxrecon_calib_offset`; the cine files),
  the imaging profiles on ACS lines are flagged `ACQ_IS_PARALLEL_CALIBRATION_AND_IMAGING`
  and the remaining ACS lines are added flagged `ACQ_IS_PARALLEL_CALIBRATION`, the same
  steps for every slice of a frame (MRIBase's `AcquisitionData` reads all slices of a
  contrast through the first slice's sampling pattern); otherwise (the mapping files, a
  separate reference scan) every ACS line is added flagged `ACQ_IS_PARALLEL_CALIBRATION`,
  shifted along the readout and placed on the phase-encode steps at which its readout and
  phase-encode energy profiles best match the imaging data's
  (`_cmrxrecon_calib_alignment`), once per slice as contrast 0 if the scan is the same in
  every frame;
- k-space whose frames hold consecutive phase-encode ranges of one k-space instead of
  repeating the sampled range (`_cmrxrecon_split_ky_ranges`; some CMRxRecon-300 Cine LAX
  files) is refused with an `ArgumentError`;
- `_ISMRMRD_VERSION`, shared by all converters and the repairs of ISMRMRD files, is the number in
  `ismrmrd/v<N>/`. It is increased whenever a change alters their output, so files made by an older
  version are not used;
- M4Raw and fully-sampled fastMRI use an all-true mask;
- CMRxRecon ships no FOV — a placeholder (matrix size in mm) is written while the
  encoding/recon matrix reflects the true dimensions.

`MRITestData.load_mat` returns the raw MATLAB arrays (`Dict`) for the CMRxRecon sources
if you want to bypass the conversion.

## Dataset indexes

The package reads one table for each source, `data/<source>.tsv`, with one row for each dataset. The
columns are the fields of `DatasetEntry`, `location.*`, `calibration.*` and `extra.*`. Lines
`#column<tab>value` at the top state the columns that are the same for all rows. Empty cells are
unknown values, and columns with unknown names are ignored, so that a new field does not need a new
version of the format. `src/catalog/table.jl` reads the tables and `catalog_table` in
`scripts/catalogs/common.jl` writes them.

The rules that turn the metadata of a provider into entries are in `scripts/catalogs/`, one file for
each source. They are not part of the package. For the sources that do not change,
`scripts/build_catalogs.jl` applies them to the maps in `scripts/maps/`. Run it after changing a rule
or a map.

The tables of `:ocmr` and `:mridata` are also published between releases. `scripts/update_catalogs.jl` writes them, with the size of every file:

- OCMR — from its `ocmr_data_attributes.csv`.
- mridata.org — collected from the pages of `mridata.org/list` (no JSON API exists).

The workflow `catalog.yml` runs the script every week and pushes the tables to `v1/` on the
`catalog` branch, where `ensure_index` fetches them. A table stays as it
was, and the workflow fails, if a request fails, if the number of datasets differs from the one
that mridata.org states, or if the package cannot read the result. The other table is still
updated. Sizes are read from the storage server of mridata.org, because the site counts every
request to a download address, `HEAD` too, as a download. `v1` is the version of the table format. A change that
older package versions cannot read needs a new folder.

Before a release, run `julia --project=. scripts/update_catalogs.jl` to update the copies in
`data/`.

A new source needs a record in `src/catalog/sources.jl`, a file with its rules in
`scripts/catalogs/`, and its table. A new kind of file also needs a `_convert` method.

## Maintainer scripts

The files in `data/` and `scripts/maps/` are built offline by the scripts in
[`scripts/`](https://github.com/hakkelt/MRITestData.jl/blob/master/scripts/README.md).
They are needed only when adding a dataset version or when an upstream archive changes.

| Script | Produces | Needs |
|---|---|---|
| `update_catalogs.jl` | `data/ocmr.tsv`, `data/mridata.tsv` | — |
| `build_catalogs.jl` | the other `data/*.tsv`, from `scripts/maps/` | — |
| `list_cmrxrecon2024_parts.jl` | `data/cmrxrecon2024*_parts.toml` | Synapse token |
| `generate_cmrxrecon2024_map.jl` | `scripts/maps/cmrxrecon2024_map.csv` | archive fragments on disk |
| `index_cmrxrecon300.jl` | `scripts/maps/cmrxrecon300_*_map.csv` + zran checkpoints | Synapse token |
| `generate_usc_speech_map.jl` | `scripts/maps/usc_speech_map.csv` | figshare access |
| `generate_m4raw_map.jl` | `scripts/maps/m4raw_map.csv` | — |
| `index_fastmri.jl` | `scripts/maps/fastmri_map.csv` (xz: knee, brain) | valid fastMRI signed URLs |
| `pack_indexes.jl` | the artifacts with the zran checkpoints, `Artifacts.toml` | `gh` to publish them |
| `index_fastmri_gz.jl` | `scripts/maps/fastmri_map.csv` + zran checkpoints (gz: prostate, breast) | valid fastMRI signed URLs |

Each script's positional arguments are stored archive keys, local paths, or signed URLs;
see [`scripts/README.md`](https://github.com/hakkelt/MRITestData.jl/blob/master/scripts/README.md)
for the full archive lists and the parallel-execution recipe.

## Documentation assets

- `docs/generate_recon_images.jl` renders the coil-combined magnitude images in
  [Reconstruction with Ristretto](@ref). They are committed rather than built live because
  reconstruction needs multi-GB real downloads (and a Synapse token).
- `docs/src/assets/browser-demo.gif` is a screen recording of a real
  `run_browser(offline = true)` session that walks through **paging** (`PgDn`),
  the **details pane** (`d`), a **string query** (`s` → `dataset=ocmr AND R!=nothing`)
  and the **column picker** (`c`). It is regenerated (not built in CI) using:
  1. **Record the cast**: Install `pexpect` (`pip install --user pexpect`) and run:
     ```bash
     python3 docs/record_browser_demo.py
     ```
     This drives the browser inside a 150×40 pseudo-terminal and writes `docs/assets/browser-demo.cast`.
  2. **Render to GIF**: Download [`agg`](https://github.com/asciinema/agg) (e.g., from [GitHub Releases](https://github.com/asciinema/agg/releases)) and render:
     ```bash
     agg --font-size 13 --fps-cap 12 --speed 1.15 --last-frame-duration 3 --theme asciinema docs/assets/browser-demo.cast docs/src/assets/browser-demo.gif
     ```
  Re-record it whenever the column set in `MRITestDataBrowser/src/browser.jl` or the key bindings change.
