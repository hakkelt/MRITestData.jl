@testitem "ExplicitImports" tags = [:quality] begin
    using ExplicitImports
    using MRITestData

    # Names their packages document but do not declare public: the functions of Tachikoma's
    # model interface, which the browser adds methods to, and the HDF5 dataset type.
    undeclared = (:view, :update!, :should_quit, :task_queue, :pre_render!, :Dataset)

    # Before Julia 1.11, names that are public but not exported count as non-public.
    test_explicit_imports(
        MRITestData;
        all_explicit_imports_are_public = VERSION >= v"1.11",
        all_qualified_accesses_are_public = VERSION >= v"1.11" ? (; ignore = undeclared) : false,
    )
end
