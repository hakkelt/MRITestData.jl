# Groups of datasets: archives of the providers, and lists in a file.

# File name of the archive that a file is in, or `nothing`.
function _archive_name(loc::FileLocation)
    loc.packing === WHOLE_FILE && return nothing
    return String(last(split(chopsuffix(loc.address, "/content"), '/')))
end

"""
    list_archives(; filters...) -> Vector{@NamedTuple{source, archive, datasets, size_bytes}}

The archives in which the providers of CMRxRecon, fastMRI, M4Raw and USC Speech publish the datasets
that match the filters of [`find_datasets`](@ref), with the number and the total size of these
datasets. `find_datasets(archive = …)` returns the datasets of an archive.

```julia
list_archives(source = :fastmri, anatomy = :knee)
download_original(find_datasets(archive = "knee_singlecoil_val.tar.xz"))
```
"""
function list_archives(; filters...)
    groups = Dict{Tuple{Symbol, String}, Vector{Int}}()
    for e in find_datasets(; filters...)
        name = _archive_name(e.location)
        name === nothing || push!(get!(Vector{Int}, groups, (e.source, name)), something(e.size_bytes, 0))
    end
    return [(; source, archive, datasets = length(groups[source, archive]), size_bytes = sum(groups[source, archive])) for (source, archive) in sort!(collect(keys(groups)))]
end

"""
    save_selection(path, entries)

Write a list of datasets to a text file, a table with a row per dataset, for
[`load_selection`](@ref).
"""
function save_selection(path::AbstractString, entries::AbstractVector{DatasetEntry})
    table = _catalog_table(entries; source = true)
    _write_file(tmp -> write(tmp, table), abspath(expanduser(path)))
    return nothing
end

"""
    load_selection(path) -> Vector{DatasetEntry}

The datasets that [`save_selection`](@ref) wrote, in the same order and as they were then. Use it
where the same datasets are needed again, such as in the jobs of an array or for a publication: the
result of [`find_datasets`](@ref) changes when a catalog is updated.
"""
function load_selection(path::AbstractString)
    table = _read_table(expanduser(path))
    return map(table.rows) do row
        source = _cell(table, row, "source")
        isempty(source) && error("$(path) is not a file written by `save_selection`: it has no column `source`")
        _table_entry(table, row, _source(Symbol(source)).name)
    end
end
