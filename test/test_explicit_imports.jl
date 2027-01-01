@testitem "ExplicitImports" tags = [:quality] begin
    using ExplicitImports
    using MRITestData

    # Names that HDF5 documents but does not declare public: the dataset type and the bindings of the C
    # library.
    undeclared = (
        :Dataset, :API, :hdf5_type_id,
        :h5t_create, :h5t_insert, :h5t_close, :h5d_read, :h5d_write,
        :H5T_COMPOUND, :H5S_ALL, :H5P_DEFAULT,
    )

    # Before Julia 1.11, names that are public but not exported count as non-public.
    test_explicit_imports(
        MRITestData;
        all_explicit_imports_are_public = VERSION >= v"1.11",
        all_qualified_accesses_are_public = VERSION >= v"1.11" ? (; ignore = undeclared) : false,
    )
end
