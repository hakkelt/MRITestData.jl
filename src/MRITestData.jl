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

# The directory for downloads, or "" before one is chosen (see settings.jl).
const CACHE_DIR = Ref{String}("")

# How many days a fetched index is used before the package looks for a newer one.
const INDEX_TTL_DAYS = 30

include("util/zran.jl")
using .Zran: Zran
include("util/tario.jl")
using .TarIO: TarIO
include("util/xz.jl")
using .XzIO: XzIO
include("catalog/sources.jl")
include("download/location.jl")
include("catalog/taxonomy.jl")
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
    _init_download_path()
    if !get(_read_settings(), "terms_notice_dismissed", false)
        @warn """
        MRITestData downloads data from external sources that have their own terms of use.
        Please review the terms before using downloaded data:
        $(terms_notice())
        To stop showing this notice, call:
          MRITestData.dismiss_terms_notice!()
        """
    end
    return nothing
end

export Source
export DatasetEntry
export list_sources, dataset, query
export CONTRASTS, TRAJECTORIES, ANATOMIES, CARDIAC_SYNC, ECHO_TYPES,
    COIL_DATA, SPLITS, COHORTS, UNDERSAMPLING_PATTERNS, ORIENTATIONS
export download_original, ismrmrd_file, cache_path, is_cached, clear_cache
export refresh_index, index_age_days
export load_ismrmrd
export run_browser
@static if VERSION >= v"1.11"
    eval(
        Expr(
            :public, :load_mat, :terms_notice, :dismiss_terms_notice!, :enable_terms_notice!,
            :set_download_path!, :set_synapse_token!, :set_fastmri_urls!, :fastmri_url_expires,
        )
    )
end

end # module
