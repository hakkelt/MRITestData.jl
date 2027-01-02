#!/usr/bin/env julia
#
# Example / validation: reconstruct a representative sample of every supported data type
# with Ristretto.jl, confirming that the `load_ismrmrd` → `AcquisitionInfo` → `reconstruct`
# pipeline works uniformly across sources, CMRxRecon modalities and the non-Cartesian
# (spiral) USC Speech data. A couple of representative slices/frames from every successful
# reconstruction are written as PNGs under `examples/results/`.
#
# Ristretto is intentionally NOT a dependency of MRITestData (reconstruction is left to the
# caller). It needs Julia 1.11 or later. The `examples/` environment has both packages:
#
#   julia --project=examples -e 'using Pkg; Pkg.instantiate()'
#   SYNAPSE_AUTH_TOKEN=<PAT> julia --project=examples examples/reconstruct_all_types.jl
#
# Optional CLI argument: a filter string that selects which data files to reconstruct,
# matched (case-insensitive, ignoring spaces/dashes/underscores/slashes) against each
# candidate's label, source name and entry id. Examples:
#
#   julia ... examples/reconstruct_all_types.jl cmrxrecon-300   # only CMRxRecon-300 entries
#   julia ... examples/reconstruct_all_types.jl usc             # only USC Speech entries
#   julia ... examples/reconstruct_all_types.jl ocmr            # only the OCMR entry
#   julia ... examples/reconstruct_all_types.jl sub001/2drt     # a single USC file by id
#
# With no argument, every candidate below is reconstructed.
#
# The CMRxRecon sources need a Synapse token (set_synapse_token! or SYNAPSE_AUTH_TOKEN);
# CMRxRecon-300 also needs the per-set member maps + zran index committed under data/
# (generate them with scripts/index_cmrxrecon300.jl). Downloads are cached under the
# Scratch space (or $RECON_CACHE if set), so re-runs are fast.

using MRITestData, Ristretto
using MRIBase: Profile
using Printf
import PNGFiles

haskey(ENV, "RECON_CACHE") && (MRITestData.CACHE_DIR[] = ENV["RECON_CACHE"])

const RESULTS_DIR = joinpath(@__DIR__, "results")

# Optional CLI filter: match if the (normalised) needle is a substring of any of the
# (normalised) label / source / id. Normalisation drops separators so e.g. "cmrxrecon-300"
# matches the "CMRxRecon300 Cine SAX" label.
_norm(s) = lowercase(replace(String(s), r"[\s\-_/]" => ""))
const FILTER = isempty(ARGS) ? nothing : _norm(ARGS[1])

function selected(label, entry)
    FILTER === nothing && return true
    hay = _norm(string(label, " ", entry.source, " ", entry.id))
    return occursin(FILTER, hay)
end

# Turn a label into a filesystem-safe filename stem.
_slug(label) = replace(lowercase(String(label)), r"[^a-z0-9]+" => "_")

# USC Speech is the package's only non-Cartesian source: a single-slice spiral real-time
# acquisition whose `.h5` holds thousands of frames, each a full set of spiral interleaves
# (here 13, indexed by `kspace_encode_step_1`) acquired in a scrambled order. Its
# `repetition` counter increments once per profile, so nothing in the file separates the
# frames: number them here, and sort the interleaves of each so that all frames share one
# trajectory. The opening frames are skipped because the signal has not reached its steady
# state yet. The third trajectory row holds the density compensation weights, which
# `AcquisitionInfo` reads. Of Cartesian data with several repetitions only number 2 is
# kept: a fastMRI prostate diffusion file holds 50 images per slice, and this is its first
# image with b = 50 s/mm².
function prepare_raw!(raw; max_frames = 8, skip_frames = 100)
    if !occursin("spiral", lowercase(get(raw.params, "trajectory", "cartesian")))
        allequal(p.head.idx.repetition for p in raw.profiles) ||
            filter!(p -> p.head.idx.repetition == 2, raw.profiles)
        return raw
    end
    ninter = length(unique(p.head.idx.kspace_encode_step_1 for p in raw.profiles))
    total = length(raw.profiles) ÷ ninter
    nframes = min(max_frames, total)
    first_frame = min(skip_frames, total - nframes)
    keep = Profile[]
    for f in 0:(nframes - 1)
        start = (first_frame + f) * ninter
        block = raw.profiles[(start + 1):(start + ninter)]
        sort!(block; by = p -> p.head.idx.kspace_encode_step_1)
        foreach(p -> p.head.idx.repetition = f, block)
        append!(keep, block)
    end
    raw.profiles = keep
    return raw
end

# Export a few representative slices/frames of a coil-combined image as grayscale PNGs. The
# spatial axes come first; the remaining ones (slices, frames, contrasts) are flattened into
# a stack, of which up to `nframes` evenly spaced images are saved. Returns the number
# written.
function export_pngs(label, img; nframes = 4)
    m = abs.(unname(img))
    nx, ny = size(m, 1), size(m, 2)
    # Crop the readout axis when CMRxRecon-style 2× oversampling leaves an empty border
    # (nx ≫ ny), so the anatomy fills the frame rather than floating in black.
    if nx >= 1.6 * ny
        lo = nx ÷ 4 + 1
        m = m[lo:(lo + nx ÷ 2 - 1), :, ntuple(_ -> Colon(), ndims(m) - 2)...]
        nx = size(m, 1)
    end
    stack = reshape(m, nx, ny, :)
    nf = size(stack, 3)
    idxs = unique(round.(Int, range(1, nf; length = min(nframes, nf))))
    mkpath(RESULTS_DIR)
    stem = _slug(label)
    n = 0
    for i in idxs
        frame = @view stack[:, :, i]
        mx = maximum(frame)
        mx > 0 || continue
        # Normalise to [0,1] and orient so x runs horizontally (transpose the (x,y) frame).
        img = permutedims(Float64.(frame) ./ mx)
        PNGFiles.save(joinpath(RESULTS_DIR, @sprintf("%s_frame%02d.png", stem, i)), img)
        n += 1
    end
    return n
end

# Reconstruct a coil-combined image. Fully-sampled data needs only the adjoint and a
# root-sum-of-squares over the coils. Undersampled data would alias that way, so solve the
# SENSE problem with conjugate gradients, using ESPIRiT coil sensitivities. They come from the
# ACS profiles where the file has them (CMRxRecon-300), otherwise from the fully sampled
# center of the k-space.
function recon(acq; undersampled::Bool)
    undersampled || return reconstruct(acq, DirectReconstruction(; coil_combination = RootSumSquares()))
    has_acs = any(g -> g.kind === :calibration, Ristretto.extra_profiles(acq))
    acq = estimate_sensitivities(
        acq; method = ESPIRiT(; calib_size = 24), calibration = has_acs ? :extra_profiles : :kspace,
    )
    return reconstruct(acq, IterativeReconstruction(; maxit = 15))
end

# Reconstruct one entry, report a finite, non-trivial image and export representative PNGs.
function try_recon(label, entry; max_bytes = 1_500_000_000)
    sz = entry.size_bytes
    if sz !== nothing && sz > max_bytes
        return println(@sprintf("%-34s SKIP  (%.0f MB > budget)", label, sz / 1.0e6))
    end
    return try
        raw = prepare_raw!(load_ismrmrd(entry))
        acq = AcquisitionInfo(raw)
        img = recon(acq; undersampled = entry.fully_sampled === false)
        ok = all(isfinite, img) && maximum(abs, img) > 0
        npng = ok ? export_pngs(label, img) : 0
        dims = join(("$name=$n" for (name, n) in zip(dimnames(img), size(img))), " ")
        println(@sprintf("%-34s %s  %-40s profiles=%-6d pngs=%d", label, ok ? "OK " : "BAD", dims, length(raw.profiles), npng))
    catch e
        println(@sprintf("%-34s ERROR: %s", label, first(sprint(showerror, e), 150)))
    end
end

# Smallest entry by known size (unknown sizes sort last).
smallest(es) = isempty(es) ? nothing : first(sort(es; by = e -> something(e.size_bytes, typemax(Int))))

# Gather every candidate (label, entry) up front, then reconstruct those matching the
# optional CLI filter. Each `nothing` entry (modality absent from the offline catalog) is
# dropped.
candidates = Pair{String, DatasetEntry}[]
add!(label, e) = (e === nothing || push!(candidates, label => e))

# CMRxRecon-300 — Cine SAX/LAX + T1/T2 mapping. `load_ismrmrd` refuses the Cine LAX files that
# split one k-space over their frame axis, which are exactly those under 150 MB.
let d3 = find_datasets(; source = :cmrxrecon300, offline = true)
    for (mod, lbl) in (
            ("Cine SAX", "CMRxRecon300 Cine SAX"), ("Cine LAX", "CMRxRecon300 Cine LAX"),
            ("T1map", "CMRxRecon300 T1 map"), ("T2map", "CMRxRecon300 T2 map"),
        )
        loadable(x) = mod != "Cine LAX" || x.size_bytes > 150_000_000
        add!(lbl, smallest(filter(x -> startswith(x.name, "CMRxRecon-300 $mod ") && loadable(x), d3)))
    end
end

# CMRxRecon2024 — Cine, Mapping, Aorta, Tagging, Flow2d, BlackBlood.
let d2 = find_datasets(; source = :cmrxrecon2024, offline = true)
    for mod in ("Cine", "Mapping", "Aorta", "Tagging", "Flow2d", "BlackBlood")
        add!("CMRxRecon2024 $mod", smallest(filter(x -> startswith(x.name, "CMRxRecon2024 $mod "), d2)))
    end
end

# mridata.org (multi-slice 2-D Cartesian) + OCMR (cardiac cine).
# The mridata.org entry is pinned (Stanford 2D FSE, ankle, 114 MB): the smallest ones are
# degenerate calibration/spectroscopy scans, and some files store k-space lines twice, which
# `AcquisitionInfo` refuses.
add!("mridata.org (2-D FSE ankle)", dataset(:mridata, "0e0b0437-866c-4f0c-ac52-1e7592c159c6"; offline = true))
let ocs = filter(e -> e.fully_sampled === true, find_datasets(; source = :ocmr, offline = true))
    add!("OCMR (cardiac cine)", isempty(ocs) ? nothing : first(ocs))
end

# USC Speech — non-Cartesian (spiral) vocal-tract rtMRI. Reconstruct a couple of
# representative sub001 utterances (smallest first to keep the range-extract cheap).
let usc = sort(
        filter(e -> e.subject_id == "sub001", find_datasets(; source = :usc_speech, offline = true));
        by = e -> something(e.size_bytes, typemax(Int)),
    )
    for e in first(usc, min(2, length(usc)))
        add!("USC Speech $(last(split(e.id, '/')))", e)
    end
end

# M4Raw — fully-sampled Cartesian low-field (0.3 T) brain. One representative validation
# member per contrast (smallest first to keep the range-extract cheap); direct recon.
let m4 = filter(e -> e.split === :val, find_datasets(; source = :m4raw, offline = true))
    for (con, lbl) in ((:t1, "T1"), (:t2, "T2"), (:fluid_attenuated, "FLAIR"))
        add!("M4Raw $lbl", smallest(filter(e -> e.contrast === con, m4)))
    end
end

# fastMRI. Prefer fully sampled entries (the knee and brain `val` and `train` splits).
let fm = find_datasets(; source = :fastmri, offline = true)
    for (lbl, pred) in (
            ("fastMRI Knee singlecoil", e -> e.anatomy === :knee && startswith(e.id, "singlecoil")),
            ("fastMRI Knee multicoil", e -> e.anatomy === :knee && startswith(e.id, "multicoil")),
            ("fastMRI Brain multicoil", e -> e.anatomy === :brain),
            ("fastMRI Prostate DIFF", e -> e.anatomy === :prostate && e.contrast === :diffusion),
            ("fastMRI Prostate T2", e -> e.anatomy === :prostate && e.contrast === :t2),
            ("fastMRI Breast", e -> e.anatomy === :breast),
        )
        matched = filter(pred, fm)
        sampled = filter(e -> e.fully_sampled === true, matched)
        add!(lbl, smallest(isempty(sampled) ? matched : sampled))
    end
end

println("=== Ristretto reconstruction across data types ===")
FILTER === nothing || println("filter: $(repr(ARGS[1]))")
println("results → $(RESULTS_DIR)")

ran = 0
for (label, e) in candidates
    selected(label, e) || continue
    global ran += 1
    try_recon(label, e)
end
ran == 0 && println(FILTER === nothing ? "(no candidates available)" : "(no candidates matched filter $(repr(ARGS[1])))")
