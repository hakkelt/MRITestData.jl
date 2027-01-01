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

# ── Terms-of-use notice ────────────────────────────────────────────────────────

"""
    MRITestData.dismiss_terms_notice!()

Do not show the notice about the terms of use of the data when the package is loaded. Call this
after you have read the terms, which `MRITestData.terms_notice()` lists.
[`enable_terms_notice!`](@ref) shows the notice again.
"""
dismiss_terms_notice!() = _store_setting("terms_notice_dismissed", true)

"""
    MRITestData.enable_terms_notice!()

Show the notice about the terms of use again when the package is loaded.
"""
enable_terms_notice!() = _store_setting("terms_notice_dismissed", nothing)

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

        The choice is kept for later sessions. To download one file to another directory, pass
        `path` to `download_original`.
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
`download_original(entry; path)` works without it.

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

# ── Credentials ────────────────────────────────────────────────────────────────

"""
    MRITestData.set_synapse_token!(token::AbstractString)

Store the Synapse Personal Access Token for downloads of `:cmrxrecon2024` and `:cmrxrecon300`. The
environment variable `SYNAPSE_AUTH_TOKEN` takes precedence.

CMRxRecon-300 needs a free Synapse account. CMRxRecon2024 also needs a completed registration for
the CMRxRecon2024 challenge, without which the token has no permission to download the data.
"""
set_synapse_token!(token::AbstractString) = _store_setting("synapse_token", String(token))

# The Synapse token, or "" if there is none.
function _synapse_token()::String
    token = get(ENV, "SYNAPSE_AUTH_TOKEN", "")
    return isempty(token) ? get(_read_settings(), "synapse_token", "") : token
end

"""
    MRITestData.needs_synapse_token(entry) -> Bool

Whether a download of `entry` needs a Synapse token and none is set, see
[`set_synapse_token!`](@ref).
"""
needs_synapse_token(e::DatasetEntry) = e.location.access === SYNAPSE_PARTS && isempty(_synapse_token())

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

Store the signed download URLs in `email`, the text of the email that
[fastmri.med.nyu.edu](https://fastmri.med.nyu.edu) sends after you request access. Only its lines of
this form are used:

```
curl -C - "https://fastmri-dataset.s3.amazonaws.com/..." --output filename.tar.xz
```

The URLs are valid for 90 days, see [`fastmri_url_expires`](@ref). The environment variable
`MRITESTDATA_FASTMRI_EMAIL`, the path of a text file with the email, takes precedence.
"""
set_fastmri_urls!(email::AbstractString) = _store_setting("fastmri_urls", _parse_fastmri_email(email))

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
    MRITestData.fastmri_url_expires() -> Union{DateTime, Nothing}

When the first of the stored fastMRI URLs expires (UTC), or `nothing` if none are stored.
"""
function fastmri_url_expires()::Union{Dates.DateTime, Nothing}
    dates = Dates.DateTime[d for d in map(_url_expires, collect(values(_fastmri_urls()))) if d !== nothing]
    return isempty(dates) ? nothing : minimum(dates)
end
