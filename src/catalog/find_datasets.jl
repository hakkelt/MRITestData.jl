"""
    find_datasets(; source = missing, text = missing, archive = missing, offline, filters...) -> Vector{DatasetEntry}

The datasets that match all filters. A filter is the name of a [`DatasetEntry`](@ref) field, or a key
of its `extra` (see [`Source`](@ref)), with

- a value, e.g. `anatomy = :knee`;
- a collection of values, e.g. `source = (:ocmr, :cmrxrecon300)`;
- a `Regex` for a field that holds a string, e.g. `scanner_model = r"prisma"i`;
- a function that takes the value and returns a `Bool`, e.g. `num_slices = >(10)`. It is not called
  for unknown values, which never match;
- `nothing`, for datasets whose value is not known;
- `missing`, for no filter.

An unknown name, and a value that the field cannot have, are errors. So is a vendor that no dataset
has.

# Keywords
- `text`: a string (upper and lower case are the same) or a `Regex` to find in any field that holds a
  string, or in `extra`.
- `archive`: the file name of an archive of the provider, see [`list_archives`](@ref).
- `offline`: whether to use the catalog on this computer. Otherwise the catalogs of OCMR and
  mridata.org are fetched on first use and then every $(CATALOG_TTL_DAYS) days. The default is `false`
  unless the environment variable `MRITESTDATA_OFFLINE` is `true`.

# Examples
```julia
find_datasets(anatomy = :knee, fully_sampled = true)
find_datasets(source = :ocmr, field_strength = (1.5, 3.0))
find_datasets(text = "prisma")
find_datasets(receiver_channels = >=(8))
find_datasets(source = :ocmr, slice_mode = "stack")      # keys of `extra`
find_datasets(source = :mridata, contrasts = >=(2))
```

The result is a table for packages that support Tables.jl: `DataFrame(find_datasets(anatomy = :knee))`.
"""
function find_datasets(;
        source = missing, text::Union{Missing, AbstractString, Regex} = missing, archive = missing,
        offline::Bool = _offline_mode(),
        filters...,
    )
    sources = _select_sources(source)
    fields, extras = Pair{Symbol, Any}[], Pair{String, Any}[]
    for (name, filter) in filters
        if hasfield(DatasetEntry, name)
            _check_filter(name, filter)
            push!(fields, name => filter)
        elseif any(s -> haskey(s.extra, String(name)), sources)
            _check_extra_filter(String(name), filter)
            push!(extras, String(name) => filter)
        else
            throw(ArgumentError("find_datasets: no field and no `extra` key of the selected sources has the name $(name)$(_similar_name(name, sources))"))
        end
    end
    needle = text isa AbstractString ? lowercase(text) : text
    entries = DatasetEntry[]
    for s in sources, e in _catalog_entries(s; offline)
        all(((name, filter),) -> _filter_hit(getfield(e, name), filter), fields) || continue
        all(((key, filter),) -> _filter_hit(get(e.extra, key, nothing), filter), extras) || continue
        _filter_hit(_archive_name(e.location), archive) || continue
        _matches_text(e, needle) && push!(entries, e)
    end
    if archive isa AbstractString && isempty(entries)
        any(e -> _archive_name(e.location) == archive, Iterators.flatten(_catalog_entries(s; offline) for s in _SOURCES)) ||
            throw(ArgumentError("find_datasets: there is no archive $(repr(archive)), see `list_archives()`"))
    end
    return entries
end

# The end of an error message, with the filter that `name` may be a misspelling of.
function _similar_name(name::Symbol, sources)
    names = [String.(fieldnames(DatasetEntry))...; (collect(keys(s.extra)) for s in sources)...]
    distance, i = findmin(known -> _edit_distance(String(name), known), names)
    return distance <= 2 ? "; did you mean `$(names[i])`?" : ""
end

function _edit_distance(a::AbstractString, b::AbstractString)
    previous = collect(0:length(b))
    for (i, x) in enumerate(a)
        current = [i]
        for (j, y) in enumerate(b)
            push!(current, min(previous[j + 1] + 1, current[j] + 1, previous[j] + (x != y)))
        end
        previous = current
    end
    return last(previous)
end

# The sources whose name passes `filter`.
function _select_sources(filter)
    _check_filter(:source, filter)
    return Base.filter(s -> _filter_hit(s.name, filter), _SOURCES)
end

const _Collection = Union{AbstractArray, Tuple, AbstractSet}

# A pair of numbers is one value of a field such as `matrix_size`, and two values of a field such as
# `field_strength`.
_is_collection(filter, holds_pairs::Bool) =
    filter isa _Collection && !(holds_pairs && filter isa NTuple{2, Real})

function _filter_hit(value, filter)::Bool
    filter === missing && return true
    filter isa Function && return value !== nothing && filter(value)::Bool
    filter isa Regex && return value isa AbstractString && occursin(filter, value)
    return _is_collection(filter, value isa Tuple) ? value in filter : value == filter
end

# Throws if `filter` can never match the field `name`.
function _check_filter(name::Symbol, filter)
    (filter === missing || filter === nothing || filter isa Function) && return nothing
    F = fieldtype(DatasetEntry, name)
    if _is_collection(filter, F >: NTuple{2, Int} || F >: NTuple{2, Float64})
        return foreach(f -> _check_filter(name, f), filter)
    end
    if name === :source && filter isa Symbol
        _source(filter)
    elseif name === :vendor && filter isa Symbol
        vendors = unique(e.vendor for s in _SOURCES for e in _catalog_entries(s; offline = true) if e.vendor !== nothing)
        filter in vendors || throw(ArgumentError("find_datasets: no dataset has the vendor $(repr(filter)), only $(join(map(repr, sort!(vendors)), ", "))"))
    elseif haskey(_VOCABULARIES, name)
        filter in _VOCABULARIES[name] ||
            throw(ArgumentError("find_datasets: $(name) = $(repr(filter)) is not one of $(_VOCABULARIES[name])"))
    elseif !_fits_field(F, filter)
        throw(ArgumentError("find_datasets: $(name) = $(repr(filter)) has the wrong type, the field has $(F)"))
    end
    return nothing
end

# Throws if `filter` can never match the values of `extra` under `key`.
function _check_extra_filter(key::String, filter)
    (filter === missing || filter === nothing || filter isa Function) && return nothing
    _is_collection(filter, false) && return foreach(f -> _check_extra_filter(key, f), filter)
    T = key in _NUMERIC_EXTRA ? Real : Union{AbstractString, Regex}
    filter isa T || throw(ArgumentError("find_datasets: $(key) = $(repr(filter)) has the wrong type, $(T <: Real ? "the values are numbers" : "the values are strings")"))
    return nothing
end

_fits_field(F::Type, value) = value isa F
_fits_field(F::Type, ::Regex) = F >: String
_fits_field(F::Type, ::AbstractString) = F >: String
_fits_field(F::Type, value::Bool) = F >: Bool
_fits_field(F::Type, ::Real) = F >: Int || F >: Float64
_fits_field(F::Type, ::NTuple{2, Real}) = F >: NTuple{2, Int} || F >: NTuple{2, Float64}

_matches_text(::DatasetEntry, ::Missing) = true
_matches_text(e::DatasetEntry, needle::Union{AbstractString, Regex}) =
    any(field -> _text_hit(getfield(e, field), needle), _STRING_FIELDS) || any(v -> _text_hit(v, needle), values(e.extra))

const _STRING_FIELDS = Tuple(f for f in fieldnames(DatasetEntry) if fieldtype(DatasetEntry, f) >: String)

_text_hit(_, _) = false
_text_hit(text::AbstractString, needle::Regex) = occursin(needle, text)
_text_hit(text::AbstractString, lowercase_needle::AbstractString) = occursin(lowercase_needle, lowercase(text))
