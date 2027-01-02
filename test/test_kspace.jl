@testitem "load: selection of profiles and k-space arrays" setup = [Fixtures] begin
    using MRITestData
    using MRIBase: MRIBase, RawAcquisitionData
    using MRIFiles: ISMRMRDFile
    using FileIO: save

    mktempdir() do tmp
        raw = load_ismrmrd(write_cartesian_fixture(joinpath(tmp, "one.h5"); nx = 16, ny = 16, ncoil = 2, accel = 2))
        lines = filter(p -> !all(iszero, p.data), raw.profiles)
        function copy_of(p; slice, contrast, flags = UInt64(0))
            q = deepcopy(p)
            q.head.idx.slice, q.head.idx.contrast, q.head.flags = slice, contrast, flags
            return q
        end
        profiles = [copy_of(p; slice = s, contrast = c) for p in lines, s in 0:2, c in 0:1]
        calibration = [copy_of(lines[4]; slice = s, contrast = 7, flags = MRIBase.ACQ_IS_PARALLEL_CALIBRATION) for s in 0:2]
        noise = copy_of(lines[1]; slice = 0, contrast = 0, flags = MRIBase.ACQ_IS_NOISE_MEASUREMENT)
        path = joinpath(tmp, "many.h5")
        save(ISMRMRDFile(path), RawAcquisitionData(raw.params, [noise; vec(profiles); calibration]))

        n = length(lines)
        @test length(load_ismrmrd(path).profiles) == 6n + 4
        # The noise scan and the calibration line of the slice come along.
        @test length(load_ismrmrd(path; slice = 1).profiles) == 2n + 2
        @test length(load_ismrmrd(path; slice = 1:2, contrast = 0).profiles) == 2n + 3
        @test_throws "no imaging profile has slice = 3" load_ismrmrd(path; slice = 3)
        @test_throws "there is no file" load_ismrmrd(joinpath(tmp, "nope.h5"))
        write(joinpath(tmp, "text.h5"), "text")
        @test_throws "not an ISMRMRD file" load_ismrmrd(joinpath(tmp, "text.h5"))

        k = load_kspace(path; slice = [0, 2])
        @test size(k.data) == (16, 16, 1, 2, 2, 2) && k.slices == [0, 2]
        @test [f.contrast for f in k.frames] == [0, 1]
        @test count(k.mask) == 4n
        @test k.data[:, k.mask[:, 1, 1, 1], 1, :, 1, 1] == permutedims(stack(p.data for p in lines), (1, 3, 2))
        @test all(iszero, k.data[:, .!k.mask[:, 1, 1, 1], :, :, 1, 1])
        @test count(k.calibration.mask) == 2 && k.noise == noise.data
        @test occursin("calibration, noise", sprint(show, k))

        @test_throws "for Cartesian data" load_kspace(write_radial_fixture(joinpath(tmp, "radial.h5")))
        @test_throws "no reference images" reference_image(first(find_datasets(source = :ocmr, offline = true)))
    end
end
