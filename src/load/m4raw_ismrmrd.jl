# Convert an M4Raw fastMRI-layout `.h5` member into a valid Cartesian ISMRMRD `.h5`, so
# M4Raw entries flow through the same `load_ismrmrd` pipeline as every other source. Each
# downloaded member holds three HDF5 datasets (fastMRI convention):
#   • `kspace`             — complex k-space, on-disk shape (slices, coils, freq, phase)
#   • `reconstruction_rss` — per-repetition RSS magnitude image (ground truth; unused here)
#   • `ismrmrd_header`     — an ISMRMRD XML header string
# One repetition is in every file.
#
# The k-space has the axes of the image, filled with zeros to 256 x 256 on both sides of the phase
# encoding (195 to 198 lines are acquired). HDF5.jl reads the on-disk (slices, coils, freq, phase) in
# reverse order, as (phase, freq, coils, slices). In the GRE files the phase encoding is along the
# other axis of the image, so the empty lines tell which axis it is.

# The k-space as (readout, phase encoding, coils, slices, 1), and whether the phase encoding is along
# the axis of the image that is the readout in the other files.
function _m4raw_canonical_kspace(a::AbstractArray)
    ndims(a) == 4 || error("expected 4-D M4Raw kspace (phase, freq, coils, slices), got $(ndims(a))-D")
    swapped = _m4raw_is_swapped(a)
    k = swapped ? a : permutedims(a, (2, 1, 3, 4))
    return reshape(k, size(k)..., 1), swapped
end

function _m4raw_is_swapped(a::AbstractArray)
    has_empty_line(dim) = any(i -> all(iszero, selectdim(a, dim, i)), axes(a, dim))
    return has_empty_line(2) && !has_empty_line(1)
end

function _convert(::Val{:m4raw}, e::DatasetEntry, original::AbstractString, dest::AbstractString)
    raw = _read_fastmri_layout(original)
    k, swapped = _m4raw_canonical_kspace(raw.kspace)
    header = _fastmri_parse_header(raw.header)
    fov = header.enc_fov_x === nothing || header.enc_fov_y === nothing ? nothing : (header.enc_fov_x, header.enc_fov_y)
    return _cmrxrecon_to_ismrmrd(
        k, _cmrxrecon_sampling_mask(k), dest;
        fov = swapped && fov !== nothing ? reverse(fov) : fov, thickness_mm = header.thickness, swapped,
        field_strength_T = e.field_strength, vendor = _vendor_name(e), model = e.scanner_model,
        sequence = _sequence_params(e, header.sequence),
    )
end
