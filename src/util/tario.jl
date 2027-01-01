# Check of a tar member header. An archive index points at the payload of a member, and the
# header in front of it tells whether the bytes decoded there are the expected ones.
# `scripts/archive_scan.jl` has the reader that lists the members of an archive.

module TarIO

const BLOCK = 512

# Extract a NUL-terminated string from a fixed-width header field.
function _cstr(b::AbstractVector{UInt8})
    z = findfirst(==(0x00), b)
    return String(b[1:(z === nothing ? length(b) : z - 1)])
end

# Parse a tar numeric field: octal ASCII, or GNU base-256 when the high bit is set.
function _tarnum(b::AbstractVector{UInt8})
    isempty(b) && return 0
    if (b[1] & 0x80) != 0
        v = Int(b[1] & 0x7f)
        for i in 2:length(b)
            v = (v << 8) | Int(b[i])
        end
        return v
    end
    s = strip(_cstr(b), [' ', '\0'])
    isempty(s) && return 0
    return parse(Int, s; base = 8)
end

"""
    header_matches(h, size) -> Bool

Whether the `BLOCK`-byte block `h` is a tar header with a valid checksum for a member of
`size` bytes.
"""
function header_matches(h::AbstractVector{UInt8}, size::Integer)
    # The checksum sums all header bytes, with its own field (8 bytes at offset 148) read as
    # blanks.
    checksum = sum(Int, h) - sum(Int, @view h[149:156]) + 8 * Int(UInt8(' '))
    try
        return _tarnum(@view h[149:156]) == checksum && _tarnum(@view h[125:136]) == size
    catch err
        err isa ArgumentError || rethrow()
        return false    # a number field that holds no octal digits
    end
end

end # module TarIO
