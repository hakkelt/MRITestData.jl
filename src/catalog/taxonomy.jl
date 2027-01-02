# The values that fields of `DatasetEntry` can have besides `nothing`, checked by its constructor.
# They are defined terms of DICOM in lower case where DICOM has the concept. The origin of each list
# is in docs/src/taxonomy.md, and the rules for new values in docs/src/internals.md.
const _VOCABULARIES = (
    cohort = (:volunteer, :patient, :phantom),
    split = (:train, :val, :test, :demo),
    coil_data = (:original, :derived),
    anatomy = (
        :heart, :aorta, :brain, :knee, :breast, :prostate,
        :pharynx_larynx, :neck, :chest, :abdomen, :other,
    ),
    contrast = (
        :t1, :t2, :t2_star, :proton_density, :diffusion, :fluid_attenuated,
        :perfusion, :stir, :tagging, :tof, :flow_encoded, :mixed,
    ),
    orientation = (:axial, :sagittal, :coronal, :oblique, :short_axis, :long_axis, :lvot),
    echo_type = (:spin, :gradient, :both),
    acquisition_dim = (1, 2, 3),
    trajectory = (:cartesian, :epi, :radial, :goldenangle, :spiral, :other),
    undersampling_pattern = (
        :uniform, :pseudo_random, :vista, :kt_gaussian,
        :kt_radial, :poisson_disc, :golden_angle,
    ),
    cardiac_sync = (:none, :realtime, :prospective, :retrospective, :paced),
    file_format = (:ismrmrd, :fastmri_h5, :matlab_v73),
)

"""
    allowed_values(field::Symbol) -> Tuple

The values that a field of [`DatasetEntry`](@ref), and so a filter of [`find_datasets`](@ref), can
have. Throws if the field has no fixed list of values. The [Taxonomy](@ref) page explains the values.

```julia
allowed_values(:split)    # (:train, :val, :test, :demo)
```
"""
function allowed_values(field::Symbol)
    haskey(_VOCABULARIES, field) && return _VOCABULARIES[field]
    names = join((repr(name) for name in keys(_VOCABULARIES)), ", ")
    throw(ArgumentError("$(repr(field)) has no fixed list of values; the fields that have one are $(names)"))
end

# `sequence` is free text, because names of pulse sequences vary too much between vendors and
# papers. It is spelled out, never abbreviated: "balanced steady-state free precession", "spoiled
# gradient echo", "echo-planar imaging", "MOLLI inversion recovery". A fast spin echo (GE) is a
# "turbo spin echo".
