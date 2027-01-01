# Where the bytes of a dataset file are, and how they are packed there.

"""
    Access

How the address of a [`FileLocation`](@ref) leads to a URL that serves byte ranges:

- `PUBLIC_URL`: the address is that URL.
- `REDIRECTING_URL`: the address redirects to it. It may be valid only for seconds.
- `SYNAPSE_PARTS`: the address names an archive that is stored on Synapse in parts of equal size,
  listed in `data/<address>_parts.toml`. Needs a Synapse token.
- `SIGNED_URL`: the address is the file name of a fastMRI archive, whose link the user has
  registered with [`set_fastmri_urls!`](@ref).
"""
@enum Access PUBLIC_URL REDIRECTING_URL SYNAPSE_PARTS SIGNED_URL

"""
    Packing

What a [`FileLocation`](@ref) points at: a file of its own (`WHOLE_FILE`) or a member of an
archive (`ZIP_MEMBER`, `TARGZ_MEMBER`, `TARXZ_MEMBER`).
"""
@enum Packing WHOLE_FILE ZIP_MEMBER TARGZ_MEMBER TARXZ_MEMBER

"""
    FileLocation(address; access = PUBLIC_URL, packing = WHOLE_FILE, kwargs...)

Where one file can be downloaded from.

- `address::String`, `access::`[`Access`](@ref): the file or archive.
- `packing::`[`Packing`](@ref): how the file is stored at that address.
- `offset::Int`: position of the first byte of the file, counted from 0. In a ZIP archive this is a
  position in the archive, in a compressed tar archive a position in the decompressed tar.
- `stored_bytes::Int`: how many bytes the file takes up from `offset` on.
- `deflated::Bool`: whether these bytes are compressed on their own (ZIP archives only).
- `size::Union{Int, Nothing}`: size of the file in bytes, `nothing` when it is not known.
"""
struct FileLocation
    address::String
    access::Access
    packing::Packing
    offset::Int
    stored_bytes::Int
    deflated::Bool
    size::Union{Int, Nothing}
end

FileLocation(
    address; access = PUBLIC_URL, packing = WHOLE_FILE, offset = 0, stored_bytes = 0,
    deflated = false, size = nothing,
) = FileLocation(address, access, packing, offset, stored_bytes, deflated, size)
