# Entries of the USC 75-speaker dataset, from `scripts/maps/usc_speech_map.csv`. A row has the
# position of a raw `.h5` file of a 2D real-time scan in the one ZIP archive of the dataset.
# `generate_usc_speech_map.jl` writes the map.
#
# Map CSV schema:
#   path, start_off, end_off, lfh_size, compressed_size, uncompressed_size, compression,
#   file_id, subject, modality, stimulus, repetition

# Convert an in-archive member path to a user-facing entry id. The member is
# `<subject>/2drt/raw/<subject>_2drt_<stem>_raw.h5`; the id keeps `<subject>/2drt/`
# and the per-utterance `<stem>`, dropping the redundant `raw/` folder, the repeated
# subject/modality filename prefix, and the `_raw.h5` suffix
# (e.g. "sub001/2drt/raw/sub001_2drt_01_vcv1_r1_raw.h5" -> "sub001/2drt/01_vcv1_r1").
function _usc_path_to_id(path::AbstractString)
    parts = split(String(path), '/')
    subject = first(parts)
    stem = replace(String(last(parts)), r"_raw\.h5$"i => "")
    stem = replace(stem, Regex("^" * subject * "_2drt_") => "")
    return string(subject, "/2drt/", stem)
end

function _usc_speech_entry(row, col)
    path = _csv_cell_str(row, col, "path")
    isempty(path) && return nothing

    # A usable entry must carry the full coordinate tuple needed to fetch it.
    file_id = _csv_cell_str(row, col, "file_id")
    location = _zip_location(row, col, REDIRECTING_URL, "https://ndownloader.figshare.com/files/$(file_id)")
    (location === nothing || isempty(file_id)) && return nothing

    subject = _csv_cell_str(row, col, "subject")
    stimulus = _csv_cell_str(row, col, "stimulus")
    repetition = _csv_cell_int(row, col, "repetition")

    id = _usc_path_to_id(path)
    label = string("USC Speech ", isempty(subject) ? first(split(id, '/')) : subject, " — ", last(split(id, '/')))

    return DatasetEntry(;
        source = :usc_speech,
        id = id,
        name = label,
        subject_id = isempty(subject) ? nothing : subject,
        cohort = :volunteer,
        repetition = repetition,
        anatomy = :pharynx_larynx,
        orientation = :sagittal,
        sequence = "spoiled gradient echo (13-interleaf spiral-out)",
        protocol_name = isempty(stimulus) ? nothing : stimulus,
        echo_type = :gradient,
        quantitative = false,
        repetition_time_ms = 6.004,
        echo_time_ms = 0.8,
        flip_angle_deg = 15.0,
        matrix_size = (84, 84),
        fov_mm = (200.0, 200.0),
        slice_thickness_mm = 6.0,
        cardiac_sync = :none,
        coil_data = :original,
        vendor = :ge,
        scanner_model = "Signa Excite",
        field_strength = 1.5,
        receiver_channels = 8,
        trajectory = :spiral,
        # The 13 spiral interleaves, collected together, fulfil the Nyquist sampling rate
        # (Lim et al., Scientific Data 2021); the raw file holds all 13.
        fully_sampled = true,
        acquisition_dim = 2,
        location = location,
    )
end

_usc_speech_entries(path::AbstractString) = _parse_offset_map(path, _usc_speech_entry)
