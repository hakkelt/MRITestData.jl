# Settings of the user, in a file that only the user can read, because it holds credentials. An
# environment variable takes precedence over a setting.

function _settings_path()
    config = get(ENV, "XDG_CONFIG_HOME", "")
    isempty(config) && (config = joinpath(homedir(), ".config"))
    return joinpath(config, "MRITestData", "settings.toml")
end

function _read_settings()::Dict{String, Any}
    path = _settings_path()
    return isfile(path) ? TOML.parsefile(path) : Dict{String, Any}()
end

# Store `value` under `key`, or remove the key if `value` is `nothing`.
function _store_setting(key::String, value)
    settings = _read_settings()
    value === nothing ? delete!(settings, key) : (settings[key] = value)
    path = _settings_path()
    mkpath(dirname(path); mode = 0o700)
    # `mktemp` creates a file that only the user can read, and `mv` keeps its permissions.
    tmp, io = mktemp(dirname(path))
    try
        TOML.print(io, settings; sorted = true)
    finally
        close(io)
    end
    mv(tmp, path; force = true)
    return nothing
end

# ── Terms of use ───────────────────────────────────────────────────────────────

# Show the terms of use of a source before the first download from it, once per user. If the settings
# cannot be written, they are shown once per session.
function _show_terms(source::Symbol)
    shown = String[name for name in get(_read_settings(), "terms_shown", String[])]
    String(source) in shown && return nothing
    s = _source(source)
    @info """
    First download from $(s.title). The data have their own terms of use:
      $(s.terms)
    What to cite: https://hakkelt.github.io/MRITestData.jl/stable/legal/
    """ _id = Symbol("terms_of_", source) maxlog = 1
    try
        _store_setting("terms_shown", push!(shown, String(source)))
    catch err
        @debug "The settings cannot be written" exception = err
    end
    return nothing
end

# ── Download path ──────────────────────────────────────────────────────────────

# The Scratch space of the package, set by `__init__`.
const _SCRATCH_DIR = Ref{String}("")

# The directory for a setting, which is a path, "cache" for the Scratch space, or "" for none.
_download_dir(setting::AbstractString) =
    isempty(setting) ? "" : setting == "cache" ? _SCRATCH_DIR[] : abspath(expanduser(setting))

function _init_download_path()
    setting = get(ENV, "MRITESTDATA_DOWNLOAD_PATH", "")
    isempty(setting) && (setting = get(_read_settings(), "download_path", "")::String)
    CACHE_DIR[] = _download_dir(setting)
    shared = get(ENV, "MRITESTDATA_SHARED_PATH", "")
    SHARED_DIRS[] = isempty(shared) ? String[dir for dir in get(_read_settings(), "shared_paths", String[])] :
        abspath.(expanduser.(split(shared, Sys.iswindows() ? ';' : ':'; keepempty = false)))
    return nothing
end

function _require_download_path()
    isempty(CACHE_DIR[]) || return nothing
    error(
        """
        No download path is configured. MRITestData does not download anything until you
        choose where files should be stored:

          MRITestData.set_download_path!("/path/to/directory")  # download into this folder
          MRITestData.set_download_path!(:cache)                # use the package Scratch cache

        or set the environment variable MRITESTDATA_DOWNLOAD_PATH before the package is loaded.

        The choice is kept for later sessions. To download one file to another directory, pass
        `dir` to `download_original`.
        """,
    )
end

"""
    MRITestData.set_download_path!(dir::AbstractString)
    MRITestData.set_download_path!(:cache)
    MRITestData.set_download_path!(nothing)

Choose the directory for downloads and for the ISMRMRD files made from them, for this and later
sessions: `dir`, which is created if it does not exist, or the Scratch space of the package.

Nothing is downloaded before a directory is chosen, or after `nothing` removes the choice:
[`download_original`](@ref), [`ismrmrd_file`](@ref) and [`load_ismrmrd`](@ref) of an entry throw. Only
`download_original(entry; dir)` works without it.

The environment variable `MRITESTDATA_DOWNLOAD_PATH` (a directory or `cache`) takes precedence when
the package is loaded.
"""
function set_download_path!(dir::AbstractString)
    isempty(dir) && throw(ArgumentError("the download path is empty"))
    path = abspath(expanduser(dir))
    mkpath(path)
    _store_setting("download_path", path)
    CACHE_DIR[] = path
    return nothing
end

function set_download_path!(which::Symbol)
    which === :cache || throw(ArgumentError("expected a directory path or `:cache`, got `:$which`"))
    _store_setting("download_path", "cache")
    CACHE_DIR[] = _SCRATCH_DIR[]
    return nothing
end

function set_download_path!(::Nothing)
    _store_setting("download_path", nothing)
    CACHE_DIR[] = ""
    return nothing
end

"""
    MRITestData.set_shared_paths!(dirs::AbstractString...)

Also look for downloaded and converted files in these directories, for this and later sessions. They
are the download directories of other users, such as one that a research group keeps on a cluster.
Files are read from there, and nothing is written to them or deleted from them. Without an argument
this removes the setting.

The environment variable `MRITESTDATA_SHARED_PATH` (directories separated by `:`, on Windows by `;`)
takes precedence when the package is loaded.
"""
function set_shared_paths!(dirs::AbstractString...)
    paths = String[abspath(expanduser(dir)) for dir in dirs]
    for path in paths
        isdir(path) || throw(ArgumentError("there is no directory $(path)"))
    end
    _store_setting("shared_paths", isempty(paths) ? nothing : paths)
    SHARED_DIRS[] = paths
    return nothing
end

# ── Credentials ────────────────────────────────────────────────────────────────

"""
    MRITestData.set_synapse_token!(token::AbstractString)
    MRITestData.set_synapse_token!(nothing)

Store the Synapse Personal Access Token for downloads of `:cmrxrecon2024` and `:cmrxrecon300`, or
remove it. The environment variable `SYNAPSE_AUTH_TOKEN` takes precedence.

CMRxRecon-300 needs a free Synapse account. CMRxRecon2024 also needs a completed registration for
the CMRxRecon2024 challenge, without which the token has no permission to download the data.
"""
function set_synapse_token!(token::AbstractString)
    isempty(token) && throw(ArgumentError("the token is empty; `nothing` removes the stored one"))
    return _store_setting("synapse_token", String(token))
end

set_synapse_token!(::Nothing) = _store_setting("synapse_token", nothing)

# The Synapse token, or "" if there is none.
function _synapse_token()::String
    token = get(ENV, "SYNAPSE_AUTH_TOKEN", "")
    return isempty(token) ? get(_read_settings(), "synapse_token", "") : token
end

"""
    MRITestData.lacks_synapse_token(entry) -> Bool

Whether a download of `entry` needs a Synapse token and none is set, see
[`set_synapse_token!`](@ref).
"""
lacks_synapse_token(e::DatasetEntry) = e.location.access === SYNAPSE_PARTS && isempty(_synapse_token())

# The `file name => signed URL` pairs in the access email of fastMRI.
function _parse_fastmri_email(text::AbstractString)
    commands = eachmatch(r"""curl\s+-C\s+-\s+"([^"]+)"\s+--output\s+(\S+)""", text)
    urls = Dict{String, String}(String(something(m[2])) => String(something(m[1])) for m in commands)
    isempty(urls) &&
        throw(ArgumentError("no `curl -C - \"<url>\" --output <file>` commands found in the provided text"))
    return urls
end

"""
    MRITestData.set_fastmri_urls!(email::AbstractString)
    MRITestData.set_fastmri_urls!(nothing)

Store the signed download URLs in `email`, the text of the email that
[fastmri.med.nyu.edu](https://fastmri.med.nyu.edu) sends after you request access, or remove the
stored ones. Only lines of this form are used:

```
curl -C - "https://fastmri-dataset.s3.amazonaws.com/..." --output filename.tar.xz
```

The URLs are valid for 90 days, see [`fastmri_urls_expire`](@ref). The environment variable
`MRITESTDATA_FASTMRI_EMAIL`, the path of a text file with the email, takes precedence.
"""
set_fastmri_urls!(email::AbstractString) = _store_setting("fastmri_urls", _parse_fastmri_email(email))
set_fastmri_urls!(::Nothing) = _store_setting("fastmri_urls", nothing)

function _fastmri_urls()::Dict{String, String}
    path = get(ENV, "MRITESTDATA_FASTMRI_EMAIL", "")
    return isempty(path) ? get(_read_settings(), "fastmri_urls", Dict{String, String}()) :
        _parse_fastmri_email(read(path, String))
end

# When a signed URL expires (UTC), or `nothing` if it does not say.
function _url_expires(url::AbstractString)
    m = match(r"[?&]Expires=(\d+)", url)
    return m === nothing ? nothing : Dates.unix2datetime(parse(Int, something(m[1])))
end

# The signed URL of a fastMRI archive, e.g. "knee_singlecoil_train.tar.xz".
function _fastmri_url(archive::AbstractString)::String
    url = get(_fastmri_urls(), archive, nothing)
    url === nothing && error(
        "No fastMRI signed URL stored for $(repr(archive)). " *
            "Call `MRITestData.set_fastmri_urls!(email)` with the text of your " *
            "fastmri.med.nyu.edu confirmation email to register the download links.",
    )
    expires = _url_expires(url)
    expires !== nothing && Dates.now(Dates.UTC) > expires && error(
        "fastMRI signed URLs expired on $(expires) UTC. Request new links at " *
            "https://fastmri.med.nyu.edu and call `MRITestData.set_fastmri_urls!(email)` again.",
    )
    return url
end

"""
    MRITestData.fastmri_urls_expire() -> Union{DateTime, Nothing}

When the first of the stored fastMRI URLs expires (UTC), or `nothing` if none are stored.
"""
function fastmri_urls_expire()::Union{Dates.DateTime, Nothing}
    dates = Dates.DateTime[d for d in map(_url_expires, collect(values(_fastmri_urls()))) if d !== nothing]
    return isempty(dates) ? nothing : minimum(dates)
end
