# Catalog data

These tables describe datasets of other providers. They are **not** covered by the MIT license
of MRITestData.jl.

| File | Source | Terms |
|---|---|---|
| `mridata.tsv` | Collected from [mridata.org/list](http://mridata.org/list) | [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/), see the [terms of mridata.org](http://mridata.org/terms) |
| `ocmr.tsv` | [Attribute table of OCMR](https://ocmr.s3.amazonaws.com/ocmr_data_attributes.csv) | [OCMR terms and conditions](https://www.ocmr.info/download/): research and educational use, no commercial use, cite [arXiv:2008.03410](https://arxiv.org/abs/2008.03410) |
| other files | File lists and byte positions in the archives of CMRxRecon2024, CMRxRecon-300, USC Speech, M4Raw and fastMRI | See the [licensing page](https://hakkelt.github.io/MRITestData.jl/stable/legal/) |

Changes to the originals: both tables hold a selection of the fields, mapped to the names and
values that MRITestData.jl uses, and the size of each file. `scripts/update_catalogs.jl` writes
them, and `scripts/build_catalogs.jl` writes the other tables.

The [`catalog` branch](https://github.com/hakkelt/MRITestData.jl/tree/catalog) has the latest
version of these two tables. A scheduled workflow updates it.
