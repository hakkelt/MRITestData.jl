# Pack the checkpoint indexes of the `.tar.gz` archives into the artifacts that the package downloads.
#
#   julia --project=. scripts/pack_indexes.jl TAG
#
# An artifact has the files of its present version, replaced by those in `scripts/indexes/<artifact>/`,
# where `index_cmrxrecon300.jl`, `index_fastmri_gz.jl` and `repair_zran_index.jl` write them. For each
# artifact that changes, this writes `scripts/indexes/<artifact>.tar.gz` and the entry in
# `Artifacts.toml`. Then publish the files as assets of the GitHub release TAG, which must be a new
# one, because released versions of the package use the files of the earlier ones:
#
#   gh release create TAG scripts/indexes/*.tar.gz --latest=false --title TAG

using Pkg.Artifacts:
    archive_artifact, artifact_hash, artifact_path, bind_artifact!, create_artifact, ensure_artifact_installed

const ARTIFACTS_TOML = normpath(joinpath(@__DIR__, "..", "Artifacts.toml"))
const INDEXES = joinpath(@__DIR__, "indexes")

function pack(name, tag)
    old = artifact_hash(name, ARTIFACTS_TOML)
    old === nothing || ensure_artifact_installed(name, ARTIFACTS_TOML)
    new = create_artifact() do dir
        for source in (old === nothing ? "" : artifact_path(old), joinpath(INDEXES, name))
            isdir(source) || continue
            for file in readdir(source)
                write(joinpath(dir, file), read(joinpath(source, file)))
            end
        end
        isempty(readdir(dir)) && error("there are no files for $(name)")
    end
    new == old && return @info "$(name) has not changed"
    tarball = joinpath(INDEXES, name * ".tar.gz")
    sha256 = archive_artifact(new, tarball)
    url = "https://github.com/hakkelt/MRITestData.jl/releases/download/$(tag)/$(name).tar.gz"
    bind_artifact!(ARTIFACTS_TOML, name, new; download_info = [(url, sha256)], lazy = true, force = true)
    return @info "packed $(name)" tarball url
end

foreach(name -> pack(name, only(ARGS)), ("cmrxrecon300_indexes", "fastmri_indexes"))
