# Loading MATLAB `.mat` files (CMRxRecon2024 distributes k-space as v7.3 .mat).
# MAT.jl auto-detects the format and reads v7.3 (HDF5-based) natively.

"""
    load_mat(path) -> Dict{String,Any}
    load_mat(entry; kwargs...) -> Dict{String,Any}

Read a MATLAB `.mat` file into a `Dict` of its variables. The file of an entry (CMRxRecon2024 and
CMRxRecon-300 have `.mat` files) is downloaded first, with the keywords of
[`download_original`](@ref).

```julia
e = list_datasets(CMRXRECON2024; offline = true)[1]
data = load_mat(e)            # downloads + reads
keys(data)                    # e.g. "kspace_full", "kspace_sub", ...
```
"""
load_mat(path::AbstractString) = MAT.matread(String(path))
load_mat(e::DatasetEntry; kwargs...) = load_mat(download_original(e; kwargs...))
