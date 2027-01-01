# API Reference

```@meta
CurrentModule = MRITestData
```

```@docs
MRITestData
```

## Sources

```@docs
Source
list_sources
terms_notice
```

## Catalog & discovery

```@docs
DatasetEntry
query
dataset
```

## Vocabularies

Field names, value vocabularies and units are anchored in the DICOM standard where a term
exists; see [Taxonomy](@ref) for the full mapping, the extensions, and the external
references consulted.

```@docs
CONTRASTS
TRAJECTORIES
ANATOMIES
CARDIAC_SYNC
ECHO_TYPES
COIL_DATA
SPLITS
COHORTS
UNDERSAMPLING_PATTERNS
ORIENTATIONS
```

## Dataset index

```@docs
refresh_index
index_age_days
```

## Download & cache

```@docs
set_download_path!
download_original
ismrmrd_file
cache_path
is_cached
clear_cache
```

## Loading

```@docs
load_ismrmrd
```

`MRITestData.load_mat` is not exported but is available for direct access to the raw
MATLAB k-space arrays of CMRxRecon2024 files; see [`load_mat`](@ref MRITestData.load_mat).

```@docs
MRITestData.load_mat
```

## Interactive browser

```@docs
run_browser
```

## Functions for settings

These functions are not exported: call them as `MRITestData.set_download_path!(…)`.

```@docs
dismiss_terms_notice!
enable_terms_notice!
set_synapse_token!
```

### fastMRI credentials

fastMRI access is form-gated; the confirmation email carries 90-day pre-signed S3 URLs.
Register them once with [`set_fastmri_urls!`](@ref MRITestData.set_fastmri_urls!) — see
[fastMRI: form-gated credentials](@ref).

```@docs
set_fastmri_urls!
fastmri_url_expires
```

