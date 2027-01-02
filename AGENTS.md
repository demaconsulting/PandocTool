# Agent Instructions for PandocTool

This document provides instructions for AI agents (such as GitHub Copilot) working on the PandocTool repository.

## Project Overview

PandocTool is a dotnet tool wrapper for [Pandoc][pandoc], the universal document converter.
The project packages Pandoc binaries for Windows and Linux platforms as a dotnet tool,
allowing multiple versions to be installed and managed via dotnet tool manifests.

## Key Project Constraints

### README.md Link Requirements

**CRITICAL**: The README.md file must only contain absolute URLs, not relative URLs.

- **Reason**: The README.md file is distributed in the NuGet package and will be displayed on NuGet.org
- **Requirement**: All links in README.md must be absolute URLs (e.g., `https://github.com/...`)
- **Format**: Use markdown link reference format for all links
- **Validation**: Verify all links are absolute before committing changes
- **Upstream**: The README must link the upstream [Pandoc repository][pandoc-repo], which is the reference for the
  source code of the packaged binaries

### License Policy

- The package license (the nuspec `<license>` and the README) is the license of the bundled tool: Pandoc's
  GPL-2.0-or-later. It is not a union of the licenses of everything Pandoc links (for example the GPL-2.0-only
  skylighting library).
- The SBOM records every bundled component with its own license, including exceptions and reviewed conclusions (for
  example texmath, which declares GPL-2.0-only and is concluded GPL-2.0-or-later).
- DEMA Consulting redistributes the unmodified upstream release and makes no source offer of its own: the upstream
  repository linked from the README is the reference for the source.
- Trust what upstream states; record what it doesn't state as a gap (`dependencies-complete: false`, or a waiver
  with its reason); don't deduce it. For example, the binaries state no version of GMP, libffi, musl or the
  MinGW-w64 runtime, so those components have none and carry a recorded waiver of the NTIA version rule.

### Link Reference Format

All markdown files should use the link reference format for better maintainability:

```markdown
Example: [link text][reference-id]

[reference-id]: https://full.url/path
```

## Code Quality Standards

### Lint Checks

Linting uses the DEMA .NET tools from the local tool manifest (`.config/dotnet-tools.json`); no Node.js or Python
is needed:

- **TextLint** (spelling), configured by `.textlint.yaml`; add only genuine technical terms to its `words` list
- **LintMark** (Markdown), configured by `.lintmark.yaml`
- **YamlLint** (YAML, including the workflows), configured by `.yamllint.yaml`

The scripts require a scope; with no arguments they print usage and exit 1 (`pwsh ./lint.ps1 -Help` lists the
switches):

- `pwsh ./fix.ps1 -Changed` applies the LintMark and YamlLint auto-fixes to the changed files
- `pwsh ./lint.ps1 -Changed` runs the checks whose inputs changed while iterating
- `pwsh ./lint.ps1 -All` runs every check; it is the CI merge gate, and all changes must pass it

`scripts/ProjectScripts.psm1` is shared verbatim across DEMA repositories: never edit it here.

## Testing Changes

Before considering work complete:

1. **Auto-fix**: Run `pwsh ./fix.ps1 -Changed`
2. **Lint**: Run `pwsh ./lint.ps1 -All` (spelling, Markdown, and YAML, including the workflows)
3. **Build Verification**: Packaging runs only in CI (see Build Process); check workflow changes on the pull request

## Project Structure

- `/pack/` - Contains the NuGet package definition, the tool wrappers, the SBOM decoration (`pandoc.decoration.yaml`),
  and the harvest script (`Get-PandocFacts.ps1`)
- `/.versionmark.yaml` - The VersionMark tools that the probe and build jobs capture
- `/lint.ps1`, `/fix.ps1` - Lint checks and auto-fixers; `/scripts/` holds their shared module
- `/.github/workflows/` - GitHub Actions workflows for build and release
- `/README.md` - Main documentation (must use absolute URLs)
- `/CODE_OF_CONDUCT.md` - Community code of conduct
- `/CONTRIBUTING.md` - Contribution guidelines
- `/SECURITY.md` - Security policy
- `/AGENTS.md` - This file, instructions for AI agents

## Build Process

The project uses GitHub Actions (`.github/workflows/build.yaml`) to:

1. Probe: run the upstream Pandoc natively on Windows and Linux, and capture with VersionMark (`.versionmark.yaml`)
   its version, the Lua version of its scripting engine, and the GHC version of its runtime system
2. Download the DotnetToolWrapper and its SBOM (`DotnetToolWrapper.spdx.json`) from its release
3. Download the Pandoc archives for Windows (x64) and Linux (x64)
4. Harvest what the binaries link with `pack/Get-PandocFacts.ps1`: the Haskell packages (with their licenses from
   Hackage), the runtime and wired-in libraries of GHC, and the C libraries, into variables and a second SbomMark
   decoration
5. Create the NuGet package; the SbomMark MSBuild extension embeds the CycloneDX and SPDX SBOMs and the third-party
   notices, from `pack/pandoc.decoration.yaml`, the generated decoration, and the wrapper SBOM
6. Verify and check the SBOMs (`sbommark verify` and `check --profile ntia-2021`), and extract the release sidecars
7. Test the package on Windows and Linux with .NET 8, 9, 10, and 11

Nothing in the SBOM is typed per release: versions, hashes, copyrights and license texts are read from the
downloaded files, the probe captures, and Hackage. A harvest that no longer matches fails the build.

Local builds are not typically performed; the CI/CD pipeline handles packaging.

## CI Testing

The build workflow includes automated testing:

- **Probe Job**: Runs the upstream Pandoc on windows-latest and ubuntu-latest and captures its versions
- **Build Job**: Runs on ubuntu-latest; checks the captures, creates the NuGet package with its SBOMs, and checks
  them
- **Test Job**: Matrix tests the exact package that the build job created on:
  - Operating Systems: Windows and Linux
  - .NET Versions: 8, 9, 10, and 11
  - Tests verify the packaged pandoc tool executes correctly by running `pandoc --version` and `pandoc --help`

## Documentation Standards

- Use clear, concise language
- Provide examples where helpful
- Keep documentation up to date with code changes
- Follow markdown formatting standards
- Use absolute URLs in README.md
- Use link reference format for all links

## Common Tasks

### Updating Dependencies

Dependencies are managed through:

- GitHub Actions versions in workflow files
- Dotnet tools in `.config/dotnet-tools.json`
- Dependabot configuration in `.github/dependabot.yml`

### Adding New Features

1. Review CONTRIBUTING.md for guidelines
2. Ensure changes maintain compatibility
3. Update documentation as needed
4. Add tests if applicable
5. Run quality checks: `pwsh ./lint.ps1 -All`

### Making Documentation Changes

1. Edit the relevant markdown file
2. Ensure README.md links are absolute URLs
3. Use link reference format
4. Run `pwsh ./fix.ps1 -Changed`, then `pwsh ./lint.ps1 -All`
5. Verify formatting is correct

## Important Notes

- **README.md URLs**: Always use absolute URLs in README.md (distributed with NuGet package)
- **Quality Checks**: Always run `pwsh ./lint.ps1 -All` before completing work
- **Link Format**: Use markdown link reference format for maintainability
- **Compatibility**: Maintain compatibility with supported .NET versions (8, 9, 10, 11)
- **License**: Project uses GPL-2.0-or-later license

## Resources

- [Pandoc Documentation][pandoc-docs]
- [Dotnet Tools Documentation][dotnet-tools]
- [GitHub Actions Documentation][github-actions]
- [Markdown Guide][markdown-guide]

[pandoc]: https://pandoc.org/
[pandoc-docs]: https://pandoc.org/
[pandoc-repo]: https://github.com/jgm/pandoc
[dotnet-tools]: https://learn.microsoft.com/en-us/dotnet/core/tools/global-tools
[github-actions]: https://docs.github.com/en/actions
[markdown-guide]: https://www.markdownguide.org/
