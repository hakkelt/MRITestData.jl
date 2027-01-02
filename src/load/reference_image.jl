# Images that the provider stored next to the k-space.

"""
    reference_image(entry; slice=nothing, name=nothing, kwargs...) -> Array{Float32, 3}

The image that the provider reconstructed from a fastMRI or M4Raw dataset, with the axes
`(x, y, slice)`, where `x` and `y` are those of [`load_kspace`](@ref). It is the center part of the
field of view for scans with readout oversampling. `slice` selects slices, counted from 0 as in
[`load_ismrmrd`](@ref). The other keywords are those of [`download_original`](@ref).

The image is the root sum of squares of the coil images (`"reconstruction_rss"`), or for single-coil
knee scans the image of the emulated coil (`"reconstruction_esc"`). `name` selects another image of the
file, such as `"trace_b1000"` or `"adc_map"` of a prostate diffusion scan.

Throws if the file has no such image: the other sources have none, and neither have the undersampled test
sets of fastMRI.
"""
function reference_image(e::DatasetEntry; slice = nothing, name::Union{AbstractString, Nothing} = nothing, kwargs...)
    e.source in (:fastmri, :m4raw) ||
        throw(ArgumentError("the files of $(e.source) have no reference images, only those of fastMRI and M4Raw"))
    return HDF5.h5open(download_original(e; kwargs...)) do h
        images = [key for key in keys(h) if key != "kspace" && ndims(h[key]::HDF5.Dataset) == 3]
        candidates = name === nothing ? ("reconstruction_esc", "reconstruction_rss") : (name,)
        i = findfirst(in(images), candidates)
        i === nothing && throw(
            ArgumentError(
                "$(e.source):$(e.id) has no image $(join(map(repr, candidates), " or ")). " *
                    (isempty(images) ? "The file has no images." : "The file has $(join(map(repr, images), ", "))."),
            ),
        )
        stored = h[candidates[i]]::HDF5.Dataset
        all_slices = 0:(size(stored, 3) - 1)
        numbers = slice === nothing ? all_slices : collect(Int, slice)
        all(in(all_slices), numbers) || throw(ArgumentError("slice = $(slice) is outside of $(all_slices)"))
        image = Array{Float32}(undef, size(stored, 1), size(stored, 2), length(numbers))
        for (j, n) in enumerate(numbers)
            image[:, :, j] = stored[:, :, n + 1]
        end
        # The phase encoding is the first axis, except in the GRE files of M4Raw.
        swapped = e.source === :m4raw && _m4raw_is_swapped(read(h["kspace"]::HDF5.Dataset))
        return swapped ? image : permutedims(image, (2, 1, 3))
    end
end
