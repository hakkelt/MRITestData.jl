# Shared ISMRMRD assembly for the sources that ship raw k-space arrays rather than complete
# ISMRMRD files (CMRxRecon2024/-300, M4Raw, fastMRI). Each source derives its own profile
# list — sampling patterns, phase-encode numbering and trajectories differ — but the
# acquisition headers, the parameter dictionary and the atomic write are identical.

# One whole-readout acquisition header. `step` is the 0-based `kspace_encode_step_1`;
# the other counters are 0-based too. `traj_dims` is 0 for Cartesian data (no per-profile
# trajectory matrix).
function _acquisition_header(;
        nx::Int, nc::Int, step::Integer, slice::Integer, counter::UInt32,
        step_2::Integer = 0, contrast::Integer = 0, repetition::Integer = 0,
        traj_dims::Int = 0, sample_time_us::Float32 = 0.0f0,
        flags::UInt64 = UInt64(0),
    )
    return AcquisitionHeader(;
        number_of_samples = UInt16(nx),
        available_channels = UInt16(nc),
        active_channels = UInt16(nc),
        center_sample = UInt16(div(nx, 2)),
        trajectory_dimensions = UInt16(traj_dims),
        sample_time_us = sample_time_us,
        read_dir = (1.0f0, 0.0f0, 0.0f0),
        phase_dir = (0.0f0, 1.0f0, 0.0f0),
        slice_dir = (0.0f0, 0.0f0, 1.0f0),
        scan_counter = counter,
        idx = EncodingCounters(;
            kspace_encode_step_1 = UInt16(step),
            kspace_encode_step_2 = UInt16(step_2),
            slice = UInt16(slice),
            contrast = UInt16(contrast),
            repetition = UInt16(repetition),
        ),
        flags = flags,
    )
end

"""
    _ismrmrd_params(; nx, ny, nz, nt, nc, kwargs...) -> Dict{String,Any}

Build the `RawAcquisitionData` parameter dictionary from the k-space dimensions.
`enc_size`/`recon_size` default to the k-space matrix and the FOVs to the matrix size (a
placeholder for sources that carry no geometry); sources that parse a scanner header pass
the real values. `enc_lim_1` defaults to the full centred phase-encode extent, and the
slice/contrast limit centres are overridable because the conventions differ per source.
The scanner (`vendor`, `model`, `field_strength_T`) is left out of the header where it is
not known, and `h1_frequency_hz` follows from the field strength unless given.
"""
function _ismrmrd_params(;
        nx::Int, ny::Int, nz::Int, nt::Int, nc::Int,
        trajectory::AbstractString = "cartesian",
        enc_size::Vector{Int} = [nx, ny, nz],
        recon_size::Vector{Int} = enc_size,
        enc_fov::Vector{Float64} = [Float64(nx), Float64(ny), Float64(nz)],
        recon_fov::Vector{Float64} = enc_fov,
        field_strength_T::Union{Real, Nothing} = nothing,
        h1_frequency_hz::Union{Integer, Nothing} = nothing,
        vendor::Union{AbstractString, Nothing} = nothing,
        model::Union{AbstractString, Nothing} = nothing,
        nrep::Int = 1,
        enc_lim_1::MRIBase.Limit = MRIBase.Limit(0, ny - 1, div(ny, 2)),
        enc_lim_2::MRIBase.Limit = MRIBase.Limit(0, 0, 0),
        slice_center::Int = div(nz, 2),
        contrast_center::Int = div(nt, 2),
    )
    params = Dict{String, Any}(
        "trajectory" => String(trajectory),
        "encodedSize" => enc_size,
        "reconSize" => recon_size,
        "encodedFOV" => enc_fov,
        "reconFOV" => recon_fov,
        "receiverChannels" => nc,
        "enc_lim_kspace_encoding_step_1" => enc_lim_1,
        "enc_lim_kspace_encoding_step_2" => enc_lim_2,
        "enc_lim_slice" => MRIBase.Limit(0, nz - 1, slice_center),
        "enc_lim_contrast" => MRIBase.Limit(0, nt - 1, contrast_center),
        "enc_lim_repetition" => MRIBase.Limit(0, nrep - 1, 0),
    )
    if h1_frequency_hz === nothing && field_strength_T !== nothing
        h1_frequency_hz = _h1_frequency(field_strength_T, vendor)
    end
    _put_optional!(params, "systemVendor", vendor)
    _put_optional!(params, "systemModel", model)
    _put_optional!(params, "systemFieldStrength_T", field_strength_T)
    _put_optional!(params, "H1resonanceFrequency_Hz", h1_frequency_hz)
    return params
end

# Resonance frequency of hydrogen in Hz: 42.577 MHz per tesla (gyromagnetic ratio over 2π).
# Siemens magnets run slightly below their nominal field, at 1.494 T and 2.8936 T.
function _h1_frequency(tesla::Real, vendor::Union{AbstractString, Nothing})::Int
    if vendor !== nothing && lowercase(vendor) == "siemens"
        tesla == 1.5 && (tesla = 1.494)
        tesla == 3.0 && (tesla = 2.8936)
    end
    return round(Int, tesla * 42_577_478.5)
end

# The vendor of a catalog entry as written in an ISMRMRD header, `nothing` when unknown.
function _vendor_name(e::DatasetEntry)
    v = e.vendor
    v === nothing && return nothing
    return v === :ge ? "GE" : titlecase(String(v))
end

# Version of the conversions to ISMRMRD. It is part of the converted file's name, so files
# converted by another version of the code are not reused: increase it whenever the output of
# any converter changes.
const _ISMRMRD_VERSION = 5

# Where the converted file of `e` is cached: next to the downloaded file.
_converted_path(e::DatasetEntry) =
    string(first(splitext(cache_path(e))), "__mrd_v", _ISMRMRD_VERSION, ".h5")

# Write `params` + `profiles` to `dest` atomically (via `<dest>.part`), so an interrupted
# conversion never leaves a half-written file in the cache.
function _write_ismrmrd(dest::AbstractString, params::Dict{String, Any}, profiles::Vector{Profile})
    mkpath(dirname(dest))
    tmp = dest * ".part"
    try
        save(ISMRMRDFile(tmp), RawAcquisitionData(params, profiles))
        mv(tmp, dest; force = true)
    catch
        isfile(tmp) && rm(tmp; force = true)
        rethrow()
    end
    return dest
end
