# Changelog

All notable changes to MRITestData.jl are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); this project uses
[semantic versioning](https://semver.org/).

## [Unreleased]

### Changed

- The package ships with the complete tables of OCMR and mridata.org (377 and 256 datasets, all
  with file sizes), so `offline = true` finds the same datasets as with a network. Newer tables
  are published weekly on the `catalog` branch of the repository, and the package fetches them
  from there. It no longer collects metadata from the two providers on the user's machine.
- **Breaking:** sources are names: `find_datasets(source = :ocmr)`, `dataset(:ocmr, id)`. The types
  (`OCMR`, …) and constants (`OCMR_SOURCE`, …) of sources are gone. `list_sources()` returns
  `Source` records with the title, homepage, terms and `extra` keys, which replace `source_name`,
  `terms_url` and `extra_schema`. mridata.org is `:mridata`.
- **Breaking:** `find_datasets` is the only search function. It replaces `query`, whose name clashed
  with `FileIO.query`, and `list_datasets`: `list_datasets(OCMR_SOURCE; …)` is
  `find_datasets(source = :ocmr; …)`. The keyword `sources` of `query` and `run_browser` is `source`.
- **Breaking:** a filter that can never match is an error: an unknown name, a value that is not in the
  vocabulary of the field, or one of a wrong type. The keyword `strict` is gone. A function is not
  called for unknown values, so `receiver_channels = >=(8)` works.
- **Breaking:** the terminal browser is a package of its own, `MRITestDataTUI`, with
  `run_browser`, the app `mridata-browser` and the query language. `query("anatomy=knee AND R<3")`
  is gone; use keywords and `filter`. MRITestData no longer depends on Tachikoma and Preferences.
- The indexes for reading CMRxRecon-300 and the prostate and breast data of fastMRI are downloaded on
  first use. The download of the package is 2.6 MB instead of 45 MB.
- All sources have a catalog table in the same format, `data/<source>.tsv`.
- **Breaking:** the download path, the Synapse token and the fastMRI links are stored for the user, in
  `~/.config/MRITestData/settings.toml`, which only the user can read, and no longer as plain text in
  `LocalPreferences.toml` of the active project. Set them again, and delete the `[MRITestData]` section
  of your `LocalPreferences.toml`. New environment variables `MRITESTDATA_DOWNLOAD_PATH` and
  `MRITESTDATA_FASTMRI_EMAIL` take precedence, as `SYNAPSE_AUTH_TOKEN` does.
- **Breaking:** the functions for settings are not exported: `MRITestData.set_download_path!(…)`.
  `set_download_path!(nothing)` replaces `unset_download_path!`.
- **Breaking:** where a file is downloaded from is in `entry.location`, and for CMRxRecon-300 also in
  `entry.calibration`. They replace `entry.url` and the dictionary `entry.locator`.
- **Breaking:** `download_dataset` is `download_original`, and `load_raw` is `load_ismrmrd`. The
  new `ismrmrd_file` returns the path of an ISMRMRD file for any dataset.
- **Breaking:** downloads are stored in `original/<source>/` and are never modified. Converted files,
  and copies of OCMR and USC Speech files with their defects repaired, are in
  `ismrmrd/v<N>/<source>/`. Files stored by earlier versions are not used; to keep a download, move
  it from `<source>/` to `original/<source>/`, unless it is from OCMR or mridata.org: those were
  modified when loaded if they had a description of ECG waveforms.
- `load_ismrmrd` of a path does not modify the file.
- All sources follow the same rule for repeating failed requests. An expired fastMRI link gives an
  error that says so.
- The values that were entered by hand for three mridata.org datasets are gone: sizes are the real
  ones, and `name` is the id, as for every other dataset of the site. `extra["downloads"]` is no
  longer recorded.
- **Breaking:** `dataset` returns a `DatasetEntry`; `DatasetHandle` is gone. An id that is not in the
  catalog gives an `ArgumentError`, also for mridata.org and OCMR.
- **Breaking:** unknown values are always `nothing`, and no longer `:unknown`. `cardiac_sync` is
  `:none` only for scans known to have none.
- **Breaking:** `DatasetEntry` has the new fields `protocol_name`, `repetition_time_ms`,
  `echo_time_ms`, `flip_angle_deg`, `matrix_size`, `fov_mm`, `slice_thickness_mm` and
  `measured_field_strength`, which were in `extra` under different names and as text for some
  sources. `approx_size_bytes` is `size_bytes`. The values of `extra` are strings, except the numbers
  `contrasts`, `repetitions` and `multi_coil_elements`.
- `text` searches all fields that hold a string, e.g. the scanner model. Fields that hold a string can
  also be filtered with a `Regex`.
- **Breaking:** in the query language of the browser, `none` is a value of `cardiac_sync`, and no
  longer stands for an unknown value.
- **Breaking:** `scanner_model` does not repeat the vendor, and a fast spin echo is a
  `"turbo spin echo"` for all sources.
- The terms of use are shown at the first download from each source, not whenever the package is
  loaded. **Breaking:** `dismiss_terms_notice!` and `enable_terms_notice!` are gone.
- **Breaking:** `fastmri_url_expires` is `fastmri_urls_expire`, and `needs_synapse_token` is
  `lacks_synapse_token`. `set_synapse_token!(nothing)` and `set_fastmri_urls!(nothing)` remove the
  stored values; an empty token is an error.
- `run_browser` takes every filter of `find_datasets`.
- **Breaking:** the keyword `path` of `download_original` is `dir`, because it is a directory.
- **Breaking:** `clear_cache(:all)` and `clear_cache(:ocmr)` replace `clear_cache()` and
  `clear_cache(; source)`, and `clear_cache(entry)` deletes the files of one dataset.
- `is_cached` of a CMRxRecon-300 dataset is `false` if its calibration file is missing.
- **Breaking:** `refresh_index` is `refresh_catalog` and returns `nothing`; `index_age_days` is
  `catalog_age_days` and throws for an unknown source.
- **Breaking:** `allowed_values(:anatomy)` replaces the constants `ANATOMIES`, `CONTRASTS`,
  `TRAJECTORIES`, `CARDIAC_SYNC`, `ECHO_TYPES`, `COIL_DATA`, `SPLITS`, `COHORTS`,
  `UNDERSAMPLING_PATTERNS` and `ORIENTATIONS`. `Source` is not exported.

### Removed

- **Breaking:** `get_download_path`, `get_synapse_token`, `get_fastmri_url`, `index_path`, and
  `set_refresh_period!`, `get_refresh_period` and `INDEX_TTL_DAYS`: a table is always fetched again
  after 30 days.
- **Breaking:** `dicom_tag`, `dicom_keyword`, `DICOM_ATTRIBUTES` and `TAXONOMY_EXTENSIONS`. The mapping
  to DICOM is in the documentation.
- **Breaking:** the fields `num_averages` and `fat_suppression`, which no source had, and
  `FAT_SUPPRESSION`.
- **Breaking:** `fetch_sizes`, `sizes_path`, `read_sizes`, `write_sizes`, and the keywords
  `progress` and `fetch_sizes` of `refresh_index`. Every entry has its size from the start.

- **Breaking:** `set_chunk_size!`, `get_chunk_size`, `set_min_file_size!`, `get_min_file_size`,
  `PARALLEL_CHUNKS` and `PARALLEL_MIN_BYTES`.
- **Breaking:** `copy_dataset`, and the field `sha256` with the keyword `verify`. No catalog has
  checksums.

### Fixed

- An unknown field name in the search overlay of the browser is shown as an error.
- `mridata-browser` has `--help`, and unknown arguments are errors.
- Converted CMRxRecon2024 files state the field of view of the oversampled readout, which is twice that
  of the image, and the size of the image. Lines of the mapping scans that were not acquired are left
  out, as they are for CMRxRecon-300.
- Converted M4Raw files have the field of view of the scan, only the acquired lines, and for GRE scans
  the right phase-encoding direction.
- Converted files state TR, TE, TI, flip angle, slice thickness, protocol and institution where they
  are known.
- Ctrl-C stops a download in scripts. In the REPL it can still fail to.
- The browser never replaces a file or deletes a folder: choosing an existing folder as the destination
  deleted it with its content. `~` stands for the home directory, and the calibration file gets the
  name of the main file.
- Several processes can download or convert the same dataset at the same time.
- `max_bytes` counts the calibration file, and is checked before anything is downloaded.
- Catalogs can be read from a download directory without write permission.
- A catalog that cannot be fetched is not requested again for an hour, unless by `refresh_catalog`.
- Error messages do not contain the signature of a download link.
- `subject_id` of fastMRI breast scans has its leading zeros, as in the file names.
- Scan parameters of CMRxRecon2024 (TR, TE, flip angle, FOV, matrix size) were those of a different
  subject for some scans, because subjects are numbered from `P001` in each of the three sets.
  `num_slices` and `num_frames` are those of the file. ISMRMRD files converted by earlier versions
  can have a wrong FOV.
- mridata.org datasets are told apart correctly as 2-D and 3-D scans.
- A download from mridata.org counts as one download on the site, not as several.
- Large downloads no longer hold the whole file in memory.
- `run_browser(offline = true)` makes no network requests.
- Browsing no longer raises the public download counters of mridata.org, which count size requests.

## [0.1.3]

### Changed

- CMRxRecon-300 T1/T2 mapping conversions hold the calibration scan once per slice, as contrast
  0, instead of once per weighting.
- The documentation and `examples/reconstruct_all_types.jl` reconstruct with
  [Ristretto.jl](https://github.com/hakkelt/Ristretto.jl), and need Julia 1.11 or later. The
  usage page also has an example for MRIReco.jl and one for BART. The package itself does not
  depend on a reconstruction package.

### Fixed

- **fastMRI prostate and breast files were converted wrongly.** The 50 diffusion images of a
  prostate file, which differ in b-value and direction, were added up; they are now separate
  repetitions. In prostate T2 files the lines sampled by two averages counted twice; each line is
  now the mean of its averages. The 83 breast partitions were written as image slices; they are
  now encoded along kz, with a three-row trajectory.
- The encoded matrix of prostate diffusion files is 200 × 150, not 200 × 300.
- Converted files state the vendor, field strength and resonance frequency of the scan.
  Every file said Siemens and 123.2 MHz, and fastMRI knee and brain files 1.5 T.
- All converted files are converted again on the next load. `clear_cache` removes the old ones.
- `field_strength = 3.0` finds the CMRxRecon2024 and mridata.org entries whose scanner reported
  2.89 T. `field_strength` is the nominal value, and the reported one is in
  `extra["measured_field_strength_tesla"]`.
- `clear_cache` deletes only files that the package wrote, not everything in a folder that is
  named like a source.
- A download by byte ranges fails with an error if the server sends other bytes than requested.
- **CMRxRecon-300 downloads are no longer silently corrupted.** The shipped archive indexes
  held a wrong decompression dictionary for many files. 336 of the 2268 `.mat` files (142
  Training, 56 Validation, 138 Test) were extracted with the right size but some wrong bytes.
  `t1map_ks`, `t2map_ks` and `t2map_calib` files were affected most. The indexes are
  corrected. **Files downloaded with an earlier version have to be downloaded again**: delete
  them with `clear_cache(; source = CMRXRECON300)`, which also removes the conversions made
  from them. (`download_dataset(entry; force = true)` does not replace the calibration file.)
- The indexes of the fastMRI prostate and breast archives were built in the same way and have
  not been checked yet.
- Extraction from `.tar.gz` archives checks the tar header in front of the file and raises an
  error if it is damaged.
- A converted ISMRMRD file is made again when the download it came from has been replaced.
- Cached OCMR files that `load_raw` patches stay valid instead of being downloaded again on
  the next use.
- `download_dataset(entry; path = dir)` no longer fails for ids that contain a directory, and
  no longer overwrites the metadata of the cached copy.
- fastMRI breast entries have the patient number as `subject_id`, not the number of the file
  within the patient, and the 558 `multicoil_test_full` brain entries are marked fully sampled.
- fastMRI brain entries have their `contrast` and `contrast_agent`, read from the file name.
- `examples/reconstruct_all_types.jl` selects USC Speech, M4Raw and fastMRI entries again.
  It filtered on catalog keys that no longer exist and skipped these sources silently.

## [0.1.2]

### Fixed

- Range requests against pre-signed URLs retry transient failures. Synapse's S3 front
  answers a fraction of valid range requests with 403 AccessDenied, so a CMRxRecon download
  of many blocks almost always failed. A range request that fails with 403 or 5xx is now
  repeated with exponential backoff, the pre-signed URL is renewed after every second
  consecutive failure (it may also have expired), and the error is rethrown after 8 attempts.
  USC Speech and M4Raw use the same retry loop and still renew an expired URL at once.
- CMRxRecon-300 cine conversions place the `Calib` lines on the right phase-encode lines.
  They are copies of imaging lines, found 2 lines above (`cine_lax`) or 1 line below
  (`cine_sax`) the centered position the converter assumed, and were written as a second
  profile on lines that already had one. The converter now finds the offset at which the
  `Calib` lines equal the imaging lines, flags the overlapping imaging profiles
  `ACQ_IS_PARALLEL_CALIBRATION_AND_IMAGING` and adds only the missing ACS lines as
  `ACQ_IS_PARALLEL_CALIBRATION` profiles; ACS lines that hold no data in any slice of a
  frame are left out. Converted files carry the converter version in their name
  (`<id>__mrd_v<N>.h5`), so conversions cached by earlier versions are converted again.
- CMRxRecon-300 T1/T2 mapping conversions place the `Calib` scan at the k-space centre.
  It is a separate reference scan with the imaging scan's k-space spacing, whose 128
  readout samples were stored 137 (T1) or 95 (T2) samples before the imaging readout
  centre, where consumers found zeros. The converter now moves the calibration samples
  along the readout and chooses its phase-encode steps where the readout and phase-encode
  energy profiles of the two scans match best (within 2 lines of the centered position in
  the files examined, a difference that only adds a phase ramp to calibration). Converted
  files are named `<id>__mrd_v3.h5`.
- CMRxRecon-300 files whose frames hold consecutive phase-encode ranges of one k-space
  (some Cine LAX files, e.g. `TrainingSet/P003`, shaped as 20 "slices" × 4 "frames" whose
  lines stop at line 96 of 132) are refused with an `ArgumentError` instead of being
  converted into frames that each hold a quarter of k-space.

## [0.1.1]

### Fixed

- `load_raw` fills in a missing receiver dwell time. The USC Speech exporter leaves
  `sample_time_us = 0` in every profile header, which made `AcquisitionData(raw)` (and any
  other consumer of the trajectory) fail with `ArgumentError: range step cannot be zero`;
  the dwell time is now recovered from the sequence's `trajectoryDescription` (4 µs for the
  2drt spirals: 2520 µs of readout over 630 samples). Non-Cartesian files whose header does
  not imply a dwell time warn instead of failing later.

## [0.1.0]

- Initial development version: `MRIDATA`, `OCMR_SOURCE`, `CMRXRECON2024`, `CMRXRECON300`,
  `USC_SPEECH`, `M4RAW` sources; self-updating catalog; Scratch-backed download cache;
  `load_raw` → `RawAcquisitionData`; `mridata-browser` terminal app.

### Added

- fastMRI source (`FASTMRI`): knee, brain, prostate and breast multi-coil k-space,
  form-gated signed URLs registered with `set_fastmri_urls!`, `.tar.xz` block-level and
  `.tar.gz` zran range-extraction.
- Configurable download location: `set_download_path!(dir)` / `set_download_path!(:cache)`,
  `get_download_path`, `unset_download_path!`. The choice is persisted in
  `LocalPreferences.toml`. **Breaking:** downloads (`download_dataset`, `copy_dataset`,
  entry-based `load_raw`) now throw until a path is configured; `set_download_path!(:cache)`
  restores the previous Scratch-cache behaviour.
- `download_dataset(x; path = dir)` downloads into `dir` for a one-off destination,
  bypassing the configured-path requirement.
- The terminal browser persists its column selection (`c`) across launches in
  `LocalPreferences.toml`.
- Documentation: `Concepts & data model`, `Tutorial`, `Glossary`, `FAQ & troubleshooting`
  and `Internals & maintainer notes` pages; undersampled (CG-SENSE) reconstruction
  example and reconstruction-method references; a screen recording (GIF) of the
  terminal browser (also demonstrating paging, the details pane and the query language).
- `CITATION.bib`.

### Changed

- Documentation restructured: archive-fetching mechanics and maintainer scripts moved
  from `Usage` to `Internals & maintainer notes`; per-source contents consolidated in
  `Dataset contents` (no longer duplicated on the home page).
- mridata.org catalog is fully scraped from `mridata.org/list`; the committed
  `data/mridata_index.toml` is only an offline fallback, no longer described as a
  "curated seed"/"overlay", and the manual "Adding datasets" workflow is dropped from the
  docs.
- `RawAcquisitionData` documentation links now point at the MRIReco.jl raw-data page;
  `MRIBase` is no longer referenced in the README/docs. The OCMR ECG-header workaround
  is no longer called out in user-facing docs (the code still applies it).
