# Write the catalog tables of the sources that do not change, `data/<source>.tsv`, from the maps in
# `scripts/maps/`.
#
#   julia --project=. scripts/build_catalogs.jl [outdir]
#
# The rules in `scripts/catalogs/` turn a row of a map into a `DatasetEntry`. Run this after changing
# a rule or a map. `update_catalogs.jl` writes the tables of OCMR and mridata.org.

include(joinpath(@__DIR__, "catalogs", "common.jl"))
for source in ("cmrxrecon2024", "cmrxrecon300", "usc_speech", "m4raw", "fastmri")
    include(joinpath(@__DIR__, "catalogs", source * ".jl"))
end

const MAPS = joinpath(@__DIR__, "maps")

function build_catalogs(outdir)
    map_path(name) = joinpath(MAPS, name * "_map.csv")
    for (source, entries) in (
            "cmrxrecon2024" => _cmrxrecon_entries(map_path("cmrxrecon2024")),
            "cmrxrecon300" => reduce(vcat, _cmrx300_entries(map_path("cmrxrecon300_" * set)) for set in _CMRX300_SETS),
            "usc_speech" => _usc_speech_entries(map_path("usc_speech")),
            "m4raw" => _m4raw_entries(map_path("m4raw")),
            "fastmri" => _fastmri_entries(map_path("fastmri")),
        )
        write(joinpath(outdir, source * ".tsv"), _catalog_table(entries))
        @info "$(source): $(length(entries)) entries"
    end
    return nothing
end

abspath(PROGRAM_FILE) == (@__FILE__) &&
    build_catalogs(isempty(ARGS) ? joinpath(@__DIR__, "..", "data") : only(ARGS))
