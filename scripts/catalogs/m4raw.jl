# Entries of M4Raw, from `scripts/maps/m4raw_map.csv`. A row has the position of an `.h5` file in one
# of the ZIP archives on Zenodo. `generate_m4raw_map.jl` writes the map.
#
# Map CSV schema:
#   path, start_off, end_off, lfh_size, compressed_size, uncompressed_size, compression,
#   archive, study, contrast, repetition, set
#
# Scanner: 0.3 T "Oper-0.3" (Ningbo Xingaoyi), four-channel head coil, 18 axial slices
# (Lyu et al., Scientific Data 2023 — see docs/src/taxonomy.md).

# Convert an in-archive member path to a user-facing entry id. The member is
# `<set>/<study>_<contrast><rep>.h5` (the ZIP top-level folder names the set); the id
# keeps `<set>/<stem>`, dropping the `.h5` suffix
# (e.g. "multicoil_val/2022061003_FLAIR01.h5" -> "multicoil_val/2022061003_FLAIR01").
function _m4raw_path_to_id(path::AbstractString, set::AbstractString)
    stem = replace(String(basename(String(path))), r"\.h5$"i => "")
    folder = isempty(set) ? "" : string(strip(String(set)), "/")
    return string(folder, stem)
end

# T1/T2 are turbo spin echo; FLAIR adds an inversion-recovery prep; GRE is a spoiled
# gradient echo. GRE was not part of the original M4Raw Scientific Data paper (which
# describes only T1w/T2w TSE and FLAIR); its T1-weighting is confirmed by the M4RawV1.5
# release notes and dataset card, which describe it as "T1w Gradient echo (GRE) data"
# (github.com/mylyu/M4Raw, Zenodo record 8056074; see docs/src/taxonomy.md).
function _m4raw_series(contrast_str::AbstractString)
    contrast_str == "T1" && return (contrast = :t1, sequence = "turbo spin echo", echo_type = :spin)
    contrast_str == "T2" && return (contrast = :t2, sequence = "turbo spin echo", echo_type = :spin)
    contrast_str == "FLAIR" && return (
        contrast = :fluid_attenuated, sequence = "turbo spin echo (inversion-recovery prepared)",
        echo_type = :spin,
    )
    contrast_str == "GRE" && return (contrast = :t1, sequence = "spoiled gradient echo", echo_type = :gradient)
    return (contrast = nothing, sequence = nothing, echo_type = nothing)
end

# Zenodo record of the dataset.
const _M4RAW_FILES_URL = "https://zenodo.org/api/records/8056074/files/"

function _m4raw_entry(row, col)
    path = _csv_cell_str(row, col, "path")
    isempty(path) && return nothing

    # A usable entry must carry the full coordinate tuple needed to fetch it.
    archive = _csv_cell_str(row, col, "archive")
    location = _zip_location(row, col, REDIRECTING_URL, string(_M4RAW_FILES_URL, archive, "/content"))
    (location === nothing || isempty(archive)) && return nothing

    contrast_str = _csv_cell_str(row, col, "contrast")
    set = _csv_cell_str(row, col, "set")
    study = _csv_cell_str(row, col, "study")
    repetition = _csv_cell_int(row, col, "repetition")
    series = _m4raw_series(contrast_str)

    id = _m4raw_path_to_id(path, set)
    label = string("M4Raw ", isempty(contrast_str) ? last(split(id, '/')) : contrast_str, " — ", last(split(id, '/')))

    return DatasetEntry(;
        source = :m4raw,
        id = id,
        name = label,
        subject_id = isempty(study) ? nothing : study,
        cohort = :volunteer,
        split = _normalize_split(set),
        repetition = repetition,
        vendor = :ningbo_xingaoyi,
        scanner_model = "Oper-0.3",
        field_strength = 0.3,
        receiver_channels = 4,
        anatomy = :brain,
        contrast = series.contrast,
        orientation = :axial,
        sequence = series.sequence,
        echo_type = series.echo_type,
        quantitative = false,
        acquisition_dim = 2,
        num_slices = 18,
        coil_data = :original,
        trajectory = :cartesian,
        # Each member holds one fully-sampled multi-slice Cartesian acquisition.
        fully_sampled = true,
        file_format = :fastmri_h5,
        location = location,
    )
end

_m4raw_entries(path::AbstractString) = _parse_offset_map(path, _m4raw_entry)
