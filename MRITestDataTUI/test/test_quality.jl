@testitem "Aqua" tags = [:quality] begin
    using Aqua
    using MRITestDataTUI

    Aqua.test_all(MRITestDataTUI)
end

@testitem "ExplicitImports" tags = [:quality] begin
    using ExplicitImports
    using MRITestDataTUI

    # The functions of Tachikoma's model interface, which its documentation describes but the package
    # does not declare public.
    undeclared = (:view, :update!, :should_quit, :task_queue, :pre_render!)

    # Before Julia 1.11, names that are public but not exported count as non-public.
    test_explicit_imports(
        MRITestDataTUI;
        all_explicit_imports_are_public = VERSION >= v"1.11",
        all_qualified_accesses_are_public = VERSION >= v"1.11" ? (; ignore = undeclared) : false,
    )
end

@testitem "JET static analysis" tags = [:quality] begin
    using JET
    using MRITestDataTUI

    JET.test_package(MRITestDataTUI; target_modules = (MRITestDataTUI,))
end
