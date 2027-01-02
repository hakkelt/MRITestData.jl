"""
    Source

A provider of datasets. [`list_sources`](@ref) returns all of them, and functions such as
[`find_datasets`](@ref) take the `name`.

# Fields
- `name::Symbol`: e.g. `:ocmr`.
- `title::String`
- `homepage::String`
- `terms::String`: address of the license or the terms of use of the data.
- `extra::Dict{String, String}`: keys of `entry.extra` that entries of this source can have, and
  what they mean.
- `updated::Bool`: whether new versions of the catalog are published between package releases.
"""
struct Source
    name::Symbol
    title::String
    homepage::String
    terms::String
    extra::Dict{String, String}
    updated::Bool
end

Source(name, title, homepage, terms; extra = Dict{String, String}(), updated = false) =
    Source(name, title, homepage, terms, extra, updated)

Base.show(io::IO, s::Source) = print(io, "Source(", repr(s.name), ", ", repr(s.title), ")")

# Keys of `extra` whose values are integers. All others are strings.
const _NUMERIC_EXTRA = ("contrasts", "repetitions", "multi_coil_elements")

const _SOURCES = [
    Source(
        :mridata, "mridata.org", "http://mridata.org", "http://mridata.org/terms"; updated = true,
        extra = Dict(
            "project" => "project that the dataset was uploaded to",
            "coil_name" => "receive coil",
            "contrasts" => "number of contrasts, e.g. echoes",
            "repetitions" => "number of repetitions",
            "upload_date" => "date of the upload",
        ),
    ),
    Source(
        :ocmr, "OCMR", "https://www.ocmr.info", "https://www.ocmr.info/download/"; updated = true,
        extra = Dict(
            "acquisition_duration_class" => "long or short",
            "slice_mode" => "individual, multiple or stack",
            "phase_wrap" => "with aliasing or no aliasing",
        ),
    ),
    Source(
        :cmrxrecon2024, "CMRxRecon2024", "https://cmrxrecon.github.io/2024/Home.html",
        "https://cmrxrecon.github.io/2024/FAQ.html";
        extra = Dict(
            "multi_coil_elements" => "number of elements of the receive coil; the files have " *
                "`receiver_channels` channels computed from them",
        ),
    ),
    Source(
        :cmrxrecon300, "CMRxRecon-300", "https://www.synapse.org/Synapse:syn52965326",
        "https://www.synapse.org/Synapse:syn52965326",
    ),
    Source(
        :usc_speech, "USC 75-Speaker Speech MRI", "https://doi.org/10.6084/m9.figshare.13725546",
        "https://creativecommons.org/licenses/by/4.0/",
    ),
    Source(
        :m4raw, "M4Raw", "https://zenodo.org/records/8056074",
        "https://creativecommons.org/licenses/by/4.0/",
    ),
    Source(:fastmri, "fastMRI", "https://fastmri.med.nyu.edu", "https://fastmri.med.nyu.edu"),
]

"""
    list_sources() -> Vector{Source}

The providers whose datasets this package can find and download.
"""
list_sources() = copy(_SOURCES)

function _source(name::Symbol)
    i = findfirst(s -> s.name === name, _SOURCES)
    i === nothing || return _SOURCES[i]
    throw(ArgumentError("unknown source $(repr(name)); the sources are $(join((repr(s.name) for s in _SOURCES), ", "))"))
end

"""
    terms_notice() -> String

The name of every source with the address of its terms of use. The first download from a source also
shows the address.
"""
function terms_notice()
    width = maximum(s -> length(string(s.name)), _SOURCES)
    return join(("  • $(rpad(s.name, width))  →  $(s.terms)" for s in _SOURCES), "\n")
end
