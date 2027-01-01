# Catalog data

These tables describe datasets of other providers. They are **not** covered by the MIT license
of MRITestData.jl.

| File | Source | Terms |
|---|---|---|
| `mridata_index.toml` | Collected from [mridata.org/list](http://mridata.org/list) | [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/), see the [terms of mridata.org](http://mridata.org/terms) |
| `ocmr_attributes.csv` | [Attribute table of OCMR](https://ocmr.s3.amazonaws.com/ocmr_data_attributes.csv) | [OCMR terms and conditions](https://www.ocmr.info/download/): research and educational use, no commercial use, cite [arXiv:2008.03410](https://arxiv.org/abs/2008.03410) |
| other files | File lists and byte positions in the archives of CMRxRecon2024, CMRxRecon-300, USC Speech, M4Raw and fastMRI | See the [licensing page](https://hakkelt.github.io/MRITestData.jl/stable/legal/) |

Changes to the originals: the mridata.org table holds a selection of the fields, with names of
vendors, anatomies and trajectories mapped to a fixed vocabulary, and both tables have the size
of each file added. `scripts/update_catalogs.jl` writes both.

The [`catalog` branch](https://github.com/hakkelt/MRITestData.jl/tree/catalog) has the latest
version of these two tables. A scheduled workflow updates it.
