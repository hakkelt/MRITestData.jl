@testitem "CMRxRecon2024 catalog (offline)" begin
    using MRITestData
    using MRITestData: _cache_basename

    all_of(f, xs) = all(f, xs)

    @testset "source registration" begin
        @test :cmrxrecon2024 in [s.name for s in list_sources()]
        @test occursin("cmrxrecon", MRITestData._source(:cmrxrecon2024).terms)
    end

    @testset "catalog loading + fields" begin
        es = find_datasets(; source = :cmrxrecon2024, offline = true)
        @test !isempty(es)
        @test es isa Vector{DatasetEntry}
        # All CMRxRecon2024 files are Siemens cardiac Cartesian, sizes known.
        @test all_of(e -> e.anatomy in (:heart, :aorta), es)
        @test all_of(e -> e.vendor === :siemens, es)
        @test all_of(e -> e.field_strength !== nothing, es)
        @test all_of(e -> e.field_strength == 3.0, es)
        @test all_of(e -> e.measured_field_strength == 2.89362, es)
        @test all_of(e -> e.trajectory === :cartesian, es)
        @test all_of(e -> e.size_bytes !== nothing, es)
        # ids are modality-rooted paths with no .mat extension.
        @test all_of(e -> !endswith(e.id, ".mat"), es)
        @test all_of(e -> !startswith(e.id, "MultiCoil/"), es)
        @test all_of(e -> !occursin("/FullSample/", e.id), es)
        # all entries are fully-sampled FullSample ground truth
        @test all_of(e -> e.fully_sampled === true, es)
        @test all_of(e -> e.location.access === MRITestData.SYNAPSE_PARTS, es)
        @test all_of(e -> e.location.packing === MRITestData.ZIP_MEMBER, es)
    end

    @testset "metadata from CSV annotations" begin
        es = find_datasets(; source = :cmrxrecon2024, offline = true)
        # Spot-check a known FullSample entry using the simplified id.
        fs = first(filter(e -> e.id == "Cine/TrainingSet/P001/cine_sax", es))
        @test fs.contrast === :mixed
        @test fs.orientation === :short_axis
        @test fs.split === :train
        @test fs.subject_id == "P001"
        # Subjects are numbered from P001 in every set.
        lax(set) = only(filter(e -> e.id == "Cine/$(set)/P001/cine_lax", es))
        @test lax("TrainingSet").matrix_size == (224, 204)
        # Slices and images of the files, e.g. 512 x 144 x 10 x 5 x 9 for this T1 map.
        t1 = only(filter(e -> e.id == "Mapping/TrainingSet/P040/T1map", es))
        @test (t1.num_slices, t1.num_frames, t1.slice_thickness_mm) == (5, 9, 5.0)
        tagging = only(filter(e -> e.id == "Tagging/TestSet/P032/tagging", es))
        @test (tagging.num_slices, tagging.num_frames) == (3, 12)
        @test fs.fully_sampled === true
        @test fs.location.address == "cmrxrecon2024"
        # Spot-check a ValidationSet entry (from the AfterCompetition archive).
        vs = first(filter(e -> e.id == "Cine/ValidationSet/P001/cine_sax", es))
        @test vs.split === :val
        @test vs.location.address == "cmrxrecon2024_aftercompetition"
        @test vs.fully_sampled === true
        # All three splits are present.
        splits = Set(e.split for e in es)
        @test :train in splits
        @test :val in splits
        @test :test in splits
    end

    @testset "filters and text" begin
        fs = find_datasets(; source = :cmrxrecon2024, offline = true, fully_sampled = true)
        @test !isempty(fs)
        @test all_of(e -> e.fully_sampled === true, fs)

        cine = find_datasets(; source = :cmrxrecon2024, contrast = :mixed, offline = true)
        @test !isempty(cine)
        @test all_of(e -> e.contrast === :mixed, cine)

        @test !isempty(find_datasets(; source = :cmrxrecon2024, text = "cine_sax", offline = true))
    end

    @testset "cache file restores the .mat extension on the id" begin
        e = find_datasets(; source = :cmrxrecon2024, offline = true)[1]
        @test !endswith(e.id, ".mat")
        @test _cache_basename(e) == string(e.id, ".mat")
        @test endswith(cache_path(e), string(e.id, ".mat"))
        @test occursin("cmrxrecon2024", cache_path(e))
    end

    @testset "synthesis of unknown file errors" begin
        # Files absent from the offset map cannot be extracted.
        @test_throws "has no dataset with the id" dataset(:cmrxrecon2024, "Cine/Nope/x.mat"; offline = true)
        # A known id round-trips through `dataset`.
        e = find_datasets(; source = :cmrxrecon2024, offline = true)[1]
        @test dataset(:cmrxrecon2024, e.id; offline = true) === e
    end
end

@testitem "CMRxRecon2024 sampling/ids (offline)" begin
    using MRITestData

    es = find_datasets(; source = :cmrxrecon2024, offline = true)

    @testset "sampling annotation present" begin
        @test all(e -> e.fully_sampled === true, es)
    end

    @testset "ids use simplified (no MultiCoil/, no FullSample/) form" begin
        @test all(e -> !startswith(e.id, "MultiCoil/"), es)
        @test all(e -> !occursin("/FullSample/", e.id), es)
    end
end

@testitem "CMRxRecon2024 .mat→ISMRMRD conversion (offline)" begin
    using MRITestData
    using MRITestData: _cmrxrecon_to_ismrmrd

    nx, ny, nc, nz, nt = 10, 8, 3, 2, 2
    k = ComplexF32.(reshape(1:(nx * ny * nc * nz * nt), nx, ny, nc, nz, nt))

    # contrast (1-based) → sorted acquired ky lines (1-based), read off the profiles
    # written into the ISMRMRD file.
    function ky_by_contrast(raw)
        d = Dict{Int, Vector{Int}}()
        for p in raw.profiles
            c = Int(p.head.idx.contrast) + 1
            push!(get!(d, c, Int[]), Int(p.head.idx.kspace_encode_step_1) + 1)
        end
        return Dict(c => sort(unique(v)) for (c, v) in d)
    end

    @testset "Task1 2D line mask (applies to every frame)" begin
        acquired = [2, 4, 5, 6]
        mask = falses(nx, ny)
        for ky in acquired
            mask[:, ky] .= true
        end
        dest = tempname() * ".h5"
        _cmrxrecon_to_ismrmrd(k, mask, dest)
        raw = load_ismrmrd(dest)
        @test lowercase(get(raw.params, "trajectory", "")) == "cartesian"
        @test size(raw.profiles[1].data) == (nx, nc)
        @test raw.params["encodedSize"][1:2] == [nx, ny]
        kbc = ky_by_contrast(raw)
        @test kbc[1] == acquired
        @test kbc[2] == acquired
        # both slices are emitted
        @test sort(unique(Int(p.head.idx.slice) for p in raw.profiles)) == [0, 1]
    end

    @testset "Task2 per-frame 3D mask (frame → contrast)" begin
        mask = falses(nx, ny, nt)
        mask[:, [2, 3], 1] .= true
        mask[:, [5, 6, 7], 2] .= true
        dest = tempname() * ".h5"
        _cmrxrecon_to_ismrmrd(k, mask, dest)
        kbc = ky_by_contrast(load_ismrmrd(dest))
        @test kbc[1] == [2, 3]
        @test kbc[2] == [5, 6, 7]
    end

    @testset "FullSample (mask = trues) → all lines, every frame" begin
        dest = tempname() * ".h5"
        _cmrxrecon_to_ismrmrd(k, trues(nx, ny), dest)
        kbc = ky_by_contrast(load_ismrmrd(dest))
        @test kbc[1] == collect(1:ny)
        @test kbc[2] == collect(1:ny)
    end

    @testset "Pseudo-radial 2D mask: a line is acquired if it holds any sample" begin
        mask = falses(nx, ny, nt)
        mask[2, 2, 1] = true; mask[5, 3, 1] = true; mask[8, 6, 1] = true   # ky 2,3,6
        mask[1, 1, 2] = true; mask[4, 4, 2] = true                          # ky 1,4
        dest = tempname() * ".h5"
        _cmrxrecon_to_ismrmrd(k, mask, dest)
        kbc = ky_by_contrast(load_ismrmrd(dest))
        @test kbc[1] == [2, 3, 6]
        @test kbc[2] == [1, 4]
    end

    @testset "the readout is oversampled, and edge lines can be missing" begin
        dest = tempname() * ".h5"
        _cmrxrecon_to_ismrmrd(
            k, trues(nx, ny), dest;
            fov = (300.0, 280.0), matrix = (nx ÷ 2, ny), thickness_mm = 8.0, sequence = (TR = 40.0, TE = nothing),
        )
        params = load_ismrmrd(dest).params
        @test params["encodedSize"] == [nx, ny, nz] && params["encodedFOV"] == [600, 280, 8nz]
        @test params["reconSize"] == [nx ÷ 2, ny, nz] && params["reconFOV"] == [300, 280, 8nz]
        @test only(params["TR"]) == 40 && !haskey(params, "TE")

        edge = copy(k)
        edge[:, 1:3, :, :, :] .= 0
        @test vec(any(MRITestData._cmrxrecon_sampling_mask(edge); dims = (1, 3))) == (1:ny .> 3)
    end

    @testset "BlackBlood 4D (no temporal axis)" begin
        kb = ComplexF32.(reshape(1:(nx * ny * nc * nz), nx, ny, nc, nz))
        mask = falses(nx, ny)
        mask[:, [3, 4]] .= true
        dest = tempname() * ".h5"
        _cmrxrecon_to_ismrmrd(kb, mask, dest)
        raw = load_ismrmrd(dest)
        @test ky_by_contrast(raw)[1] == [3, 4]
        @test size(raw.profiles[1].data) == (nx, nc)
    end
end

@testitem "CMRxRecon2024 transparent load — TrainingSet (network)" tags = [:network] begin
    using MRITestData

    es = find_datasets(; source = :cmrxrecon2024, offline = true)
    training = filter(e -> e.split === :train, es)
    @test !isempty(training)
    fs = first(sort(training; by = e -> something(e.size_bytes, typemax(Int))))
    raw = mktempdir() do dir
        old = MRITestData.CACHE_DIR[]
        MRITestData.CACHE_DIR[] = dir
        try
            load_ismrmrd(fs)
        finally
            MRITestData.CACHE_DIR[] = old
        end
    end
    @test lowercase(get(raw.params, "trajectory", "")) == "cartesian"
    @test !isempty(raw.profiles)
end

@testitem "CMRxRecon2024 transparent load — AfterCompetition (network)" tags = [:network] begin
    using MRITestData

    es = find_datasets(; source = :cmrxrecon2024, offline = true)
    aftercomp = filter(e -> e.location.address == "cmrxrecon2024_aftercompetition", es)
    @test !isempty(aftercomp)
    # Smallest entry across ValidationSet and TestSet, fetched via Synapse range requests.
    fs = first(sort(aftercomp; by = e -> something(e.size_bytes, typemax(Int))))
    raw = mktempdir() do dir
        old = MRITestData.CACHE_DIR[]
        MRITestData.CACHE_DIR[] = dir
        try
            load_ismrmrd(fs)
        finally
            MRITestData.CACHE_DIR[] = old
        end
    end
    @test lowercase(get(raw.params, "trajectory", "")) == "cartesian"
    @test !isempty(raw.profiles)
end
