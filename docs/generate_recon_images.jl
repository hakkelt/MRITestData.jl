#!/usr/bin/env julia
#
# Maintainer tool — render the representative reconstructed slices shown in the docs'
# "Reconstruction with Ristretto" section (docs/src/assets/recon/*.png).
#
# These are pre-generated and committed rather than built live, because reconstruction needs
# real data downloads from Synapse/OCMR/mridata (a token and several GB) — unsuitable for a
# `@example` block in the Documenter build. Run this once in the docs environment, with a
# Synapse token configured:
#
#   SYNAPSE_AUTH_TOKEN=<PAT> julia --project=docs docs/generate_recon_images.jl
#
# Downloads are cached (set $RECON_CACHE to reuse a cache across runs).

ENV["GKSwstype"] = "100"   # headless GR
using MRITestData, Ristretto, MIRTjim, Plots

haskey(ENV, "RECON_CACHE") && (MRITestData.CACHE_DIR[] = ENV["RECON_CACHE"])
outdir = normpath(joinpath(@__DIR__, "src", "assets", "recon"))
mkpath(outdir)

# Root-sum-of-squares of the coil images: aliased if the data is undersampled.
recon_rss(acq) = abs.(unname(reconstruct(acq, DirectReconstruction(; coil_combination = RootSumSquares()))))

# CG-SENSE with ESPIRiT maps estimated from the ACS profiles of the file.
function recon_sense(acq)
    acq = estimate_sensitivities(acq; method = ESPIRiT(; calib_size = 24), calibration = :extra_profiles)
    return abs.(unname(reconstruct(acq, IterativeReconstruction(; maxit = 15))))
end

smallest(es) = first(sort(es; by = e -> something(e.size_bytes, typemax(Int))))
pick(src, pred) = smallest(filter(pred, find_datasets(; source = src, offline = true)))

using Statistics: quantile

function save_montage(vol3d, file, title; rotate = false)
    # Crop the readout (1st) axis when it is ~2× oversampled, as CMRxRecon acquires it —
    # this drops the empty oversampled border so the heart fills the frame.
    nx, ny = size(vol3d, 1), size(vol3d, 2)
    if nx >= 1.6 * ny
        lo = nx ÷ 4 + 1
        vol3d = vol3d[lo:(lo + nx ÷ 2 - 1), :, :]
    end
    # A clockwise quarter turn of the displayed image.
    rotate && (vol3d = reverse(permutedims(vol3d, (2, 1, 3)); dims = 1))
    # Normalize to a robust maximum: clip a handful of hot pixels so the anatomy is not crushed
    # to black. Filter out NaNs/Infs, which would make the quantile NaN and crash GR.
    valid = filter(isfinite, vec(vol3d))
    hi = isempty(valid) ? 0.0 : quantile(valid, 0.995)
    hi > 0 && (vol3d = vol3d ./ hi)
    n = size(vol3d, 3)
    ncol = n == 1 ? 1 : (n <= 3 ? n : 3)
    jim(vol3d; title = title, color = :grays, clim = (0, 1), ncol = ncol)
    savefig(joinpath(outdir, file))
    return println("wrote ", file, "  ", size(vol3d))
end

# CMRxRecon-300 Cine (short-axis): slice stack at one cardiac frame. The data is undersampled
# (R≈3), so the direct reconstruction is aliased and CG-SENSE is not.
sax = AcquisitionInfo(load_ismrmrd(pick(:cmrxrecon300, e -> startswith(e.name, "CMRxRecon-300 Cine SAX "))))
sax_direct, sax_sense = recon_rss(sax), recon_sense(sax)
frame = cld(size(sax_sense, 4), 2)
save_montage(sax_direct[:, :, :, frame], "cmrxrecon300_cine_sax.png", "Wrong method: direct reconstruction (aliased)")
save_montage(sax_sense[:, :, :, frame], "cmrxrecon300_cine_sax_sense.png", "Right method: CG-SENSE")

# CMRxRecon2024 BlackBlood: dark-blood anatomical slices (single contrast).
bb = recon_rss(AcquisitionInfo(load_ismrmrd(pick(:cmrxrecon2024, e -> startswith(e.name, "CMRxRecon2024 BlackBlood ")))))
save_montage(bb, "cmrxrecon2024_blackblood.png", "CMRxRecon2024 BlackBlood (slices)")

# mridata.org: slices through a 3-D Cartesian brain volume with every k-space line acquired
# (396 MB), subsampled for display. The entry is pinned because the smallest ones in the index
# are calibration and spectroscopy scans.
mr = recon_rss(AcquisitionInfo(load_ismrmrd(dataset(:mridata, "25952770-5d0e-4cc1-917d-a77538f44a08"; offline = true))))
zk = round.(Int, range(size(mr, 3) ÷ 4, 3 * size(mr, 3) ÷ 4; length = 6))
# The sagittal slices are rotated so that the head is upright.
save_montage(mr[:, :, zk], "mridata_3d.png", "mridata.org (3-D volume slices)"; rotate = true)

# OCMR: one cardiac cine frame.
oc = recon_rss(AcquisitionInfo(load_ismrmrd(first(filter(e -> e.fully_sampled === true, find_datasets(; source = :ocmr, offline = true))))))
save_montage(oc[:, :, 1:1], "ocmr_cine.png", "OCMR (cardiac cine frame)")

println("done → ", outdir)
