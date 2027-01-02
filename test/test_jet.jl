@testitem "JET static analysis" tags = [:quality] begin
    using JET
    using MRITestData

    JET.test_package(MRITestData; target_modules = (MRITestData,))

    @testset "@test_call on public API (offline)" begin
        # Argument-level analysis of the offline catalog/cache surface. These do not
        # hit the network (offline = true) and do not require the extensions.
        @test_call target_modules = (MRITestData,) find_datasets(; source = :ocmr, offline = true)
        @test_call target_modules = (MRITestData,) find_datasets(; source = :mridata, offline = true)
        @test_call target_modules = (MRITestData,) dataset(:ocmr, "fs_0001_1_5T"; offline = true)
        @test_call target_modules = (MRITestData,) catalog_age_days(:ocmr)
    end
end
