using Documenter
using Documenter.Remotes: GitHub
using MRITestData
using MRITestDataBrowser

# Explicit remote so docs build even when no git remote is configured locally.
const REPO = GitHub("hakkelt", "MRITestData.jl")

makedocs(
    sitename = "MRITestData.jl",
    format = Documenter.HTML(
        prettyurls = get(ENV, "CI", nothing) == "true",
        repolink = "https://github.com/hakkelt/MRITestData.jl",
        assets = ["assets/favicon.ico"],
    ),
    pages = [
        "Home" => "index.md",
        "Concepts & data model" => "concepts.md",
        "Tutorial" => "tutorial.md",
        "Usage" => "usage.md",
        "Interactive browser" => "browser.md",
        "Dataset contents" => "datasets.md",
        "Taxonomy" => "taxonomy.md",
        "Glossary" => "glossary.md",
        "FAQ & troubleshooting" => "faq.md",
        "Licensing & legal" => "legal.md",
        "API Reference" => "api.md",
        "Internals & maintainer notes" => "internals.md",
    ],
    modules = [MRITestData, MRITestDataBrowser],
    repo = REPO,
    remotes = nothing,
    checkdocs = :public,
)

deploydocs(
    repo = "github.com/hakkelt/MRITestData.jl.git",
    push_preview = false,
)
