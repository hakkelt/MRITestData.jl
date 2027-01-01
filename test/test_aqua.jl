@testitem "Aqua" tags = [:quality] begin
    using Aqua
    using MRITestData

    Aqua.test_all(MRITestData)
end
