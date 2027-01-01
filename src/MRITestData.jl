"""
    MRITestData

Find and download free MRI k-space datasets, and load them for reconstruction.

[`query`](@ref) searches the catalog of all sources ([`list_sources`](@ref)), and
[`load_ismrmrd`](@ref) downloads a dataset and returns its raw data, whatever the format of the
file. [`ismrmrd_file`](@ref) returns the path of an ISMRMRD file instead.

```julia
using MRITestData
entries = query(source = :ocmr, field_strength = 1.5)
MRITestData.set_download_path!(:cache)  # once per machine: where downloads go
raw = load_ismrmrd(first(entries))
```

!!! warning "Terms of use of the data"
    The MIT license of this package covers its code only. Data are governed by the license or terms
    of each provider, which `MRITestData.terms_notice()` lists.
"""
module MRITestData

using Scratch: @get_scratch!
using Downloads: Downloads
using TOML: TOML
using ProgressMeter: ProgressMeter
using Dates: Dates
using Preferences: load_preference, set_preferences!
using PrecompileTools: @compile_workload

import MAT
import CodecZlib
using HDF5: HDF5
using MRIFiles: ISMRMRDFile
using FileIO: save
using MRIBase:
    MRIBase,
    RawAcquisitionData,
    Profile,
    AcquisitionHeader,
    EncodingCounters

# Lazily-populated cache directory (set in __init__ to the package scratchspace).
const CACHE_DIR = Ref{String}("")

"""
    MRITestData.INDEX_TTL_DAYS

`Ref{Int}` holding how many days a fetched dataset index stays fresh before it is
fetched again. Defaults to `30`. Set `MRITestData.INDEX_TTL_DAYS[] = n`
to change the refresh period. Use [`MRITestData.set_refresh_period!`](@ref) to
persist the value across sessions.
"""
const INDEX_TTL_DAYS = Ref(30)

include("util/zran.jl")
using .Zran: Zran
include("util/tario.jl")
using .TarIO: TarIO
include("util/xz.jl")
using .XzIO: XzIO
include("catalog/sources.jl")
include("download/location.jl")
include("catalog/taxonomy.jl")
include("catalog/dicom_map.jl")
include("catalog/catalog.jl")
include("catalog/table.jl")
include("download/cache.jl")
include("download/reader.jl")
include("catalog/index_cache.jl")
include("catalog/query.jl")
include("catalog/query_expr.jl")
include("download/extract.jl")
include("download/fetch.jl")
include("catalog/display.jl")
include("browse.jl")
include("load/ismrmrd.jl")
include("load/mat.jl")
include("load/ismrmrd_build.jl")
include("load/fastmri_layout.jl")
include("load/cmrxrecon_ismrmrd.jl")
include("load/m4raw_ismrmrd.jl")
include("load/fastmri_ismrmrd.jl")
include("settings.jl")
include("precompile.jl")

function __init__()
    _SCRATCH_DIR[] = @get_scratch!("datasets")
    # Apply persisted preferences to the runtime Refs.
    _apply_download_path_preference()
    INDEX_TTL_DAYS[] = get_refresh_period()
    if !_terms_accepted()
        @warn """
        MRITestData downloads data from external sources that have their own terms of use.
        Please review the terms before using downloaded data:
        $(terms_notice())
        To permanently suppress this notice, call:
          MRITestData.dismiss_terms_notice!()
        """
    end
    return nothing
end

export Source
export DatasetEntry
export list_sources, dataset, query
export dicom_tag, dicom_keyword, DICOM_ATTRIBUTES, TAXONOMY_EXTENSIONS
export CONTRASTS, TRAJECTORIES, ANATOMIES, CARDIAC_SYNC, ECHO_TYPES,
    COIL_DATA, SPLITS, COHORTS, UNDERSAMPLING_PATTERNS, ORIENTATIONS
export download_original, ismrmrd_file, cache_path, is_cached, clear_cache
export refresh_index, index_path, index_age_days
export load_ismrmrd
export run_browser
export dismiss_terms_notice!, enable_terms_notice!
export set_refresh_period!, get_refresh_period
export set_download_path!, get_download_path, unset_download_path!
export set_synapse_token!, get_synapse_token
export set_fastmri_urls!, get_fastmri_url, fastmri_url_expires

end # module
