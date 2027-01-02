<#
.SYNOPSIS
    Reads what the Pandoc binaries of a release link, for the SBOM.

.DESCRIPTION
    Writes two files for SbomMark (pack/DemaConsulting.PandocTool.csproj):

    - Facts: a flat JSON object of decoration variables for pack/pandoc.decoration.yaml (the versions of the Pandoc
      packages and of GHC, and the title of the embedded citation style).
    - Decoration: a decoration file (JSON) with one component for each library that the binaries link, and the
      relationships that put each into the archive of the platform whose binary links it.

    GHC builds every Haskell package into the binary with its unit id ('aeson-2.3.3.0-<hash>', 'text-2.1.3-6dfe' or
    'pandoc-3.15-inplace'), which the binary keeps as a string. The Haskell packages are those unit ids:
    - the packages of the cabal store of the Pandoc build, whose license, copyright and maintainer come from their
      .cabal file on Hackage at that version;
    - the libraries that ship with GHC (the same, from Hackage), and the wired-in libraries (base, ghc-prim, ...) and
      the runtime system, whose unit ids carry no version: their versions and facts come from the GHC source at the
      release tag of the GHC version that the probe jobs read from 'pandoc +RTS --info'.
    On Windows, cabal shortens the names of the store to 14 characters and their versions to 8 ('ansi-terminal_'),
    so a shortened name is matched with the full names of the other binary; a name that no full name explains fails.

    The C libraries are found by text that only their code carries; the versions of Lua and zlib come from their
    version strings. GMP, libffi and the C runtimes record no version in the binaries, so their versions come from
    what built them, with cross-checks against the binaries:
    - libffi: GHC builds its RTS with the libffi of libffi-tarballs in its source archive (configure defaults to it).
      On Windows, the official bindist (verified by its SHA-256) must link it (Cffi in the rts package) and carry its
      ffi.h; on Linux, the binary must carry the /proc maps format of the tramp.c of that libffi, which Alpine's
      libffi does not have.
    - GMP and the MinGW-w64 runtime of Windows: GHC builds GMP in tree on Windows, so the bindist's ghc-gmp.h has its
      version, which must be the one of gmp-tarballs in the source archive. The runtime is the crt package that the
      GHC source pins (mk/get-win32-tarballs.py): its libmingwex.a must be the bindist's, and the clang that built it
      must be the one that the debug information of pandoc.exe names. The binary must have been linked with this
      bindist: each GHC library unit of pandoc.exe (text-2.1.3-6dfe, ...) must be in its package database.
    - Linux links GMP and musl from the Alpine image of its build, which Pandoc does not pin, so these two have no
      version, with a recorded waiver of the NTIA version rule.

    Everything is required: a binary that no longer has the expected form, an unknown license and a failed download
    fail the script, so a Pandoc update that changes what it links is noticed instead of producing a stale SBOM.

.PARAMETER WindowsBinary
    pandoc.exe of the Windows archive.

.PARAMETER LinuxBinary
    bin/pandoc of the Linux archive.

.PARAMETER PandocVersion
    The Pandoc release; the pandoc unit of both binaries must have this version.

.PARAMETER GhcVersionWindows
    The GHC version that 'pandoc.exe +RTS --info' reports (the probe job).

.PARAMETER GhcVersionLinux
    The GHC version that 'pandoc +RTS --info' reports (the probe job).

.PARAMETER Facts
    The JSON file of variables to write.

.PARAMETER Decoration
    The decoration file (JSON) to write.

.PARAMETER WorkFolder
    A folder for the GHC downloads (the source archive, the Windows bindist and its toolchain package). It needs tar
    with xz and zstd, as on Linux.
#>
param(
    [Parameter(Mandatory)] [string] $WindowsBinary,
    [Parameter(Mandatory)] [string] $LinuxBinary,
    [Parameter(Mandatory)] [string] $PandocVersion,
    [Parameter(Mandatory)] [string] $GhcVersionWindows,
    [Parameter(Mandatory)] [string] $GhcVersionLinux,
    [Parameter(Mandatory)] [string] $Facts,
    [Parameter(Mandatory)] [string] $Decoration,
    [Parameter(Mandatory)] [string] $WorkFolder
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# The archive components of pack/pandoc.decoration.yaml, which contain what their binary links
$platforms = [ordered]@{
    windows = @{
        Binary  = $WindowsBinary
        Ghc     = $GhcVersionWindows
        Archive = 'purl:pkg:github/jgm/pandoc@${pandoc-version}?arch=x86_64&os=windows'
    }
    linux   = @{
        Binary  = $LinuxBinary
        Ghc     = $GhcVersionLinux
        Archive = 'purl:pkg:github/jgm/pandoc@${pandoc-version}?arch=x86_64&os=linux'
    }
}

# The packages of the Pandoc repository, which are Pandoc itself (pack/pandoc.decoration.yaml)
$pandocPackages = 'pandoc', 'pandoc-cli', 'pandoc-lua-engine', 'pandoc-server'

# The wired-in libraries of GHC, whose unit ids carry no version, with their .cabal file in the GHC source
$wiredIn = [ordered]@{
    'base'             = 'libraries/base/base.cabal'
    'ghc-prim'         = 'libraries/ghc-prim/ghc-prim.cabal'
    'ghc-internal'     = 'libraries/ghc-internal/ghc-internal.cabal'
    'ghc-bignum'       = 'libraries/ghc-bignum/ghc-bignum.cabal'
    'template-haskell' = 'libraries/template-haskell/template-haskell.cabal'
}
$requiredWiredIn = 'base', 'ghc-prim', 'ghc-internal', 'ghc-bignum'

# Legacy cabal license names, mapped as Cabal maps them (Distribution.License.licenseToSPDX)
$legacyLicenses = @{
    'BSD2'       = 'BSD-2-Clause'
    'BSD3'       = 'BSD-3-Clause'
    'BSD4'       = 'BSD-4-Clause'
    'MIT'        = 'MIT'
    'ISC'        = 'ISC'
    'GPL-2'      = 'GPL-2.0-only'
    'GPL-3'      = 'GPL-3.0-only'
    'LGPL-2.1'   = 'LGPL-2.1-only'
    'LGPL-3'     = 'LGPL-3.0-only'
    'AGPL-3'     = 'AGPL-3.0-only'
    'MPL-2.0'    = 'MPL-2.0'
    'Apache-2.0' = 'Apache-2.0'
}

# The SPDX license identifiers that a cabal file may state; any other identifier fails, to be reviewed and added
$spdxLicenses = @(
    '0BSD', 'Apache-2.0', 'BSD-2-Clause', 'BSD-3-Clause', 'BSL-1.0', 'CC0-1.0', 'GPL-2.0-only', 'GPL-2.0-or-later',
    'GPL-3.0-only', 'GPL-3.0-or-later', 'ISC', 'LGPL-2.1-only', 'LGPL-2.1-or-later', 'LGPL-3.0-only',
    'LGPL-3.0-or-later', 'MIT', 'MPL-2.0', 'Unlicense', 'Zlib'
)

# Reviewed conclusions for packages whose license is not what their .cabal file declares. A review holds only for the
# version and the declared license that were reviewed: another version, another declared license, or a package that
# is no longer linked fails the script, to be reviewed again. The component keeps the declared license, with the
# reviewed one as its concluded license and the reason in its description.
$reviewedLicenses = @{
    'texmath' = @{
        Version  = '0.13.5'
        Declared = 'GPL-2'
        License  = 'GPL-2.0-or-later'
        Reason   = 'texmath 0.13.5 declares the legacy GPL-2 (GPL-2.0-only in Cabal), but its sources grant "either version 2 of the License, or (at your option) any later version" (for example src/Text/TeXMath.hs, by John MacFarlane), and its LICENSE is the GPL v2 text.'
    }
}

# The C libraries that the binaries link statically, each found by text that only its code carries. Their versions
# come from what built them (see the description of the script), or are unknown; Lua and zlib follow apart.
$cLibraries = @(
    @{
        Id          = 'gmp'
        Name        = 'GNU Multiple Precision Arithmetic Library'
        Supplier    = [ordered]@{ organization = 'The GMP project'; url = 'https://gmplib.org/' }
        License     = 'LGPL-3.0-or-later OR GPL-2.0-or-later'
        Homepage    = 'https://gmplib.org/'
        Purl        = 'pkg:generic/gmp'
        Evidence    = @{ windows = 'GNU MP: Cannot allocate memory'; linux = 'GNU MP: Cannot allocate memory' }
        Cpe         = 'cpe:2.3:a:gmplib:gmp:{0}:*:*:*:*:*:*:*'
        Description = 'The GMP backend of ghc-bignum (the integer-gmp library) links GMP statically.'
    },
    @{
        Id          = 'libffi'
        Name        = 'libffi'
        Supplier    = [ordered]@{ person = 'Anthony Green'; url = 'https://sourceware.org/libffi/' }
        License     = 'MIT'
        Homepage    = 'https://sourceware.org/libffi/'
        Purl        = 'pkg:generic/libffi'
        Evidence    = @{ windows = "`0ffi_call_win64`0"; linux = "`0LIBFFI_TMPDIR`0" }
        Cpe         = 'cpe:2.3:a:libffi_project:libffi:{0}:*:*:*:*:*:*:*'
        Description = 'The GHC runtime system links libffi statically.'
    },
    @{
        Id          = 'musl'
        Name        = 'musl libc'
        Supplier    = [ordered]@{ person = 'Rich Felker'; url = 'https://musl.libc.org/' }
        License     = 'MIT'
        Homepage    = 'https://musl.libc.org/'
        Purl        = 'pkg:generic/musl'
        Evidence    = @{ linux = "`0MUSL_LOCPATH`0" }
        Cpe         = 'cpe:2.3:a:musl-libc:musl:{0}:*:*:*:*:*:*:*'
        Description = 'The C library of the Alpine Linux build, linked statically.'
    },
    @{
        Id          = 'mingw-w64-runtime'
        Name        = 'MinGW-w64 runtime'
        Supplier    = [ordered]@{ organization = 'The mingw-w64 project'; url = 'https://www.mingw-w64.org/' }
        License     = 'LicenseRef-mingw-w64-runtime'
        LicenseText = @'
Copyright (c) 2009, 2010, 2011, 2012, 2013 by the mingw-w64 project

This license has been certified as open source. It has also been designated as GPL compatible by the Free Software Foundation (FSF).

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

1. Redistributions in source code must retain the accompanying copyright notice, this list of conditions, and the following disclaimer.
2. Redistributions in binary form must reproduce the accompanying copyright notice, this list of conditions, and the following disclaimer in the documentation and/or other materials provided with the distribution.
3. Names of the copyright holders must not be used to endorse or promote products derived from this software without prior written permission from the copyright holders.
4. The right to distribute this software or to use it for any purpose does not give you the right to use Servicemarks (sm) or Trademarks (tm) of the copyright holders. Use of them is covered by separate agreement with the copyright holders.
5. If any files are modified, you must cause the modified files to carry prominent notices stating that you changed the files and the date of any change.

Disclaimer

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS ``AS IS'' AND ANY EXPRESSED OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDERS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
'@
        Copyright   = 'Copyright (c) 2009, 2010, 2011, 2012, 2013 by the mingw-w64 project'
        Homepage    = 'https://www.mingw-w64.org/'
        Purl        = 'pkg:generic/mingw-w64-runtime'
        Evidence    = @{ windows = 'mingw-w64-crt' }
        Description = 'The C runtime startup code and libraries of the MinGW-w64 toolchain of GHC, linked statically. Parts of the runtime carry further notices (COPYING.MinGW-w64-runtime.txt of the mingw-w64 sources).'
    }
)

# The text of a binary, one character for each byte
function Read-Binary([string] $Path) {
    return [System.Text.Encoding]::Latin1.GetString([System.IO.File]::ReadAllBytes($Path))
}

# The named groups of the first match of a pattern in a binary
function Get-Match([string] $Platform, [string] $Text, [string] $Pattern) {
    $match = [regex]::Match($Text, $Pattern)
    if (-not $match.Success) { throw "Pattern '$Pattern' not found in the $Platform binary" }
    $groups = @{}
    foreach ($group in $match.Groups) { $groups[$group.Name] = $group.Value }
    return $groups
}

# A text from the network, with retries of failed requests and broken connections
function Get-Text([string] $Uri, [switch] $AllowMissing) {
    for ($attempt = 1; ; $attempt++) {
        try {
            $response = Invoke-WebRequest -Uri $Uri -SkipHttpErrorCheck -UseBasicParsing
            if ($response.StatusCode -eq 200) {
                if ($response.Content -is [byte[]]) { return [System.Text.Encoding]::UTF8.GetString($response.Content) }
                return [string]$response.Content
            }
            if ($response.StatusCode -eq 404 -and $AllowMissing) { return $null }
            $failure = "status $($response.StatusCode)"
        } catch {
            $failure = $_.Exception.Message
        }
        if ($attempt -ge 4) { throw "GET $Uri failed: $failure" }
        Write-Host "GET $Uri failed ($failure); retrying"
        Start-Sleep -Seconds (5 * $attempt)
    }
}

# A file from the network, with retries of failed requests and broken connections
function Get-File([string] $Uri, [string] $Path) {
    for ($attempt = 1; ; $attempt++) {
        try {
            Invoke-WebRequest -Uri $Uri -OutFile $Path -UseBasicParsing
            return
        } catch {
            if ($attempt -ge 4) { throw "GET $Uri failed: $($_.Exception.Message)" }
            Write-Host "GET $Uri failed ($($_.Exception.Message)); retrying"
            Start-Sleep -Seconds (5 * $attempt)
        }
    }
}

# A downloaded file, which must have the SHA-256 that a SHA256SUMS file of its publisher gives for its name
function Get-VerifiedFile([string] $BaseUri, [string] $Sums, [string] $Name, [string] $Path) {
    $line = @($Sums -split "`r?`n" | Where-Object { $_ -match "^(?<hash>[0-9a-fA-F]{64})\s+\*?(\./)?$([regex]::Escape($Name))$" })
    if ($line.Count -ne 1) { throw "$BaseUri/SHA256SUMS has $($line.Count) entries for $Name" }
    $expected = ($line[0] -split '\s+')[0].ToLowerInvariant()
    if ((Test-Path -LiteralPath $Path) -and (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() -eq $expected) { return }
    Get-File "$BaseUri/$Name" $Path
    $actual = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $expected) { throw "$Name has the SHA-256 $actual, not $expected" }
}

# The output lines of tar, which must succeed
function Invoke-Tar([string[]] $Arguments) {
    $output = & tar @Arguments
    if ($LASTEXITCODE -ne 0) { throw "tar $($Arguments -join ' ') failed with exit code $LASTEXITCODE" }
    return $output
}

# The one value of a named group that a pattern matches in a list of lines
function Get-Single([string[]] $Lines, [string] $Pattern, [string] $What) {
    $values = @($Lines | ForEach-Object { [regex]::Match($_, $Pattern) } | Where-Object Success |
            ForEach-Object { $_.Groups['value'].Value } | Sort-Object -Unique)
    if ($values.Count -ne 1) { throw "Expected one $What, found $($values.Count): $($values -join ', ')" }
    return $values[0]
}

# The top-level fields of a .cabal file (lower-case names, continuation lines joined with new lines), and the
# location of its 'source-repository head'
function ConvertFrom-Cabal([string] $Text) {
    $fields = @{}
    $current = $null
    $section = $null
    foreach ($line in ($Text -split "`r?`n")) {
        if ($line -match '^\s*--') { continue }
        if ($line -match '^(?<key>[A-Za-z][A-Za-z0-9-]*)\s*:(?<value>.*)$') {
            $section = $null
            $current = $Matches.key.ToLowerInvariant()
            $fields[$current] = $Matches.value.Trim()
        } elseif ($line -match '^\S') {
            $current = $null
            $section = ($line.Trim() -replace '\s+', ' ').ToLowerInvariant()
        } elseif ($section -eq 'source-repository head' -and $line -match '^\s+location\s*:\s*(?<location>\S+)') {
            if (-not $fields.ContainsKey('x-repository')) { $fields['x-repository'] = $Matches.location }
        } elseif ($current -and $line -match '\S') {
            $fields[$current] = ($fields[$current] + "`n" + $line.Trim()).Trim()
        }
    }
    return $fields
}

# The SPDX expression of the license field of a .cabal file
function ConvertTo-SpdxLicense([string] $Package, [string] $License) {
    if ($legacyLicenses.ContainsKey($License)) { return $legacyLicenses[$License] }
    foreach ($token in ($License -split '[\s()]+' | Where-Object { $_ })) {
        if ($token -notin 'AND', 'OR' -and $token -cnotin $spdxLicenses) {
            throw "$Package states the license '$License': '$token' is not mapped to an SPDX identifier"
        }
    }
    return $License
}

# The supplier of a package: its maintainers (or, without any, its authors)
function Get-Supplier([string] $Package, [hashtable] $Fields, [string] $Url) {
    $text = if ($Fields['maintainer']) { $Fields['maintainer'] } elseif ($Fields['author']) { $Fields['author'] }
    if (-not $text) { throw "$Package names neither a maintainer nor an author" }
    $names = [System.Collections.Generic.List[string]]::new()
    $emails = [System.Collections.Generic.List[string]]::new()
    foreach ($entry in ($text -split '\s*[,\n]\s*' | Where-Object { $_ })) {
        if ($entry -match '<(?<email>[^<>\s]+@[^<>\s]+)>') { $emails.Add($Matches.email) }
        $name = ($entry -replace '<[^>]*>', '').Trim()
        if ($name -match '^[^\s@]+@[^\s@]+$') { $emails.Add($name) } elseif ($name) { $names.Add($name) }
    }
    $supplier = [ordered]@{}
    if ($names.Count -eq 1) { $supplier.person = $names[0] }
    elseif ($names.Count -gt 1) { $supplier.organization = $names -join ', ' }
    else { $supplier.organization = $emails -join ', ' }
    if ($emails.Count -gt 0) { $supplier.email = $emails[0] }
    $supplier.url = $Url
    return $supplier
}

# The shortened name or version of a cabal store on Windows (cabal-install, hashedInstalledPackageIdShort)
function Get-Shortened([string] $Value, [int] $Length) {
    if ($Value.Length -le $Length) { return $Value }
    return $Value.Substring(0, $Length - 1) + '_'
}

# A text for a decoration value, where '${' would start a variable
function ConvertTo-Literal([string] $Value) {
    return $Value.Replace('${', '$${')
}

# The id of the component of a package
function Get-ComponentId([string] $Name, [string] $Version) {
    return "hs-$($Name.ToLowerInvariant())--$($Version.Replace('.', '-'))"
}

# --- Read the binaries ---

$unitPattern = [regex]::new(
    '\x00(?<name>[0-9]*[A-Za-z][A-Za-z0-9]*(?:-[0-9]*[A-Za-z][A-Za-z0-9]*)*(?:-?_)?)' +
    '-(?<version>[0-9]+(?:\.[0-9]+)*_?)-(?<id>[0-9a-f]{64}|[0-9a-f]{40}|[0-9a-f]{4}|inplace)(?=[\x00:-])',
    'Compiled, CultureInvariant')
$subLibraryPattern = [regex]::new(
    '\x00(?<name>[0-9]*[A-Za-z][A-Za-z0-9]*(?:-[0-9]*[A-Za-z][A-Za-z0-9]*)*)-(?<version>[0-9]+(?:\.[0-9]+)*)' +
    '-l-(?<library>[A-Za-z0-9-]+?)-(?:[0-9a-f]{64}|[0-9a-f]{40})(?=[\x00:])',
    'Compiled, CultureInvariant')
$wiredInPattern = [regex]::new(
    '\x00(?<name>' + (($wiredIn.Keys | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')(?=[\x00:])',
    'Compiled, CultureInvariant')

$binaries = @{}
foreach ($platform in $platforms.Keys) {
    $info = $platforms[$platform]
    Write-Host "Reading the $platform binary $($info.Binary)"
    $text = Read-Binary $info.Binary
    $binaries[$platform] = $text

    # Unit ids: name|version -> the distinct ids
    $units = @{}
    foreach ($match in $unitPattern.Matches($text)) {
        $key = "$($match.Groups['name'].Value)|$($match.Groups['version'].Value)"
        if (-not $units.ContainsKey($key)) { $units[$key] = [System.Collections.Generic.HashSet[string]]::new() }
        [void]$units[$key].Add($match.Groups['id'].Value)
    }
    $info.Units = $units

    # Sublibraries: name|version -> the names of its sublibraries (name-version-l-library-hash)
    $subLibraries = @{}
    foreach ($match in $subLibraryPattern.Matches($text)) {
        $key = "$($match.Groups['name'].Value)|$($match.Groups['version'].Value)"
        if (-not $subLibraries.ContainsKey($key)) { $subLibraries[$key] = [System.Collections.Generic.HashSet[string]]::new() }
        [void]$subLibraries[$key].Add($match.Groups['library'].Value)
        if (-not $units.ContainsKey($key)) { $units[$key] = [System.Collections.Generic.HashSet[string]]::new() }
        [void]$units[$key].Add("l-$($match.Groups['library'].Value)")
    }
    $info.SubLibraries = $subLibraries
    $info.WiredIn = @($wiredInPattern.Matches($text) | ForEach-Object { $_.Groups['name'].Value } | Sort-Object -Unique)
    foreach ($name in $requiredWiredIn) {
        if ($name -notin $info.WiredIn) { throw "The $platform binary has no unit of the wired-in library $name" }
    }
    Write-Host "  $($units.Count) versioned units; wired-in: $($info.WiredIn -join ', ')"
}

# --- The Pandoc packages, and the shortened names of Windows ---

# The packages with full names, with the number of their units: the library and its sublibraries. Windows also
# shortens the unit id of a sublibrary to name-version-hash, so a package has one shortened unit for each of them.
# Only the platform with full names shows which units are sublibraries (name-version-l-library-hash), so the count
# comes from there: a sublibrary that one platform builds and the other does not makes the counts differ and fails the
# script for a review, rather than being guessed.
$fullPackages = @{}
foreach ($platform in $platforms.Keys) {
    foreach ($key in $platforms[$platform].Units.Keys) {
        $name, $version = $key -split '\|'
        if (-not $name.EndsWith('_') -and -not $version.EndsWith('_') -and $name -notin $pandocPackages) {
            if (-not $fullPackages.ContainsKey($key)) {
                $fullPackages[$key] = @{ Name = $name; Version = $version; SubLibraries = [System.Collections.Generic.HashSet[string]]::new() }
            }
            if ($platforms[$platform].SubLibraries.ContainsKey($key)) {
                $fullPackages[$key].SubLibraries.UnionWith($platforms[$platform].SubLibraries[$key])
            }
        }
    }
}

$pandocFacts = [ordered]@{}
$pandocUnits = @{}
foreach ($platform in $platforms.Keys) {
    $info = $platforms[$platform]
    $packages = @{}
    $own = @{}
    foreach ($key in $info.Units.Keys) {
        $name, $version = $key -split '\|'
        $ids = $info.Units[$key]
        if ($name -in $pandocPackages) {
            if (-not $ids.SetEquals([string[]]@('inplace'))) { throw "The $platform binary has $name $version from outside the Pandoc build" }
            if ($pandocUnits.ContainsKey($name) -and $pandocUnits[$name] -ne $version) {
                throw "The binaries have $name $($pandocUnits[$name]) and $version"
            }
            $pandocUnits[$name] = $version
            $own[$name] = $version
            continue
        }
        if (-not $name.EndsWith('_') -and -not $version.EndsWith('_')) {
            $packages[$key] = $fullPackages[$key]
            continue
        }

        # A shortened unit id: the full packages that shorten to it, which must account for each distinct unit (the
        # library and the sublibraries of each)
        $candidates = @($fullPackages.Values | Where-Object {
                (Get-Shortened $_.Name 14) -ceq $name -and (Get-Shortened $_.Version 8) -ceq $version -and
                ($_.Name -ne $name -or $_.Version -ne $version)
            })
        $expected = ($candidates | ForEach-Object { 1 + $_.SubLibraries.Count } | Measure-Object -Sum).Sum
        if ($candidates.Count -eq 0 -or $ids.Count -ne $expected) {
            throw "The $platform binary has $($ids.Count) unit(s) $name-$version, which the full names " +
            "$(($candidates | ForEach-Object { "$($_.Name)-$($_.Version)" }) -join ', ') do not explain"
        }
        foreach ($candidate in $candidates) { $packages["$($candidate.Name)|$($candidate.Version)"] = $candidate }
    }
    if ($own['pandoc'] -ne $PandocVersion) { throw "The $platform binary is not pandoc $PandocVersion" }
    foreach ($name in 'pandoc-lua-engine', 'pandoc-server') {
        if (-not $own.ContainsKey($name)) { throw "The $platform binary has no unit of $name" }
    }
    $info.Packages = $packages
}
foreach ($name in 'pandoc-lua-engine', 'pandoc-server') { $pandocFacts["$name-version"] = $pandocUnits[$name] }

# --- GHC: the wired-in libraries and the runtime system, from the GHC source at the release tag ---

$ghcComponents = @{}
foreach ($platform in $platforms.Keys) {
    $info = $platforms[$platform]
    $ghc = $info.Ghc
    # ghc-internal.cabal.in takes its version from @ProjectVersionForLib@, which m4/fp_setup_project_version.m4 of GHC
    # defines for a one-digit patch level only (a two-digit one sets ProjectVersionInt instead), so another version
    # fails here rather than guessing; the Windows bindist check below confirms the versions derived here.
    if ($ghc -notmatch '^(?<major>\d+)\.(?<minor>\d{1,2})\.(?<patch>\d)$') {
        throw "GHC '$ghc' is not major.minor.patch with a one-digit patch level, for which GHC defines the ghc-internal version"
    }
    $forLib = '{0}.{1:D2}0{2}' -f $Matches.major, [int]$Matches.minor, $Matches.patch

    # ghc-boot-th has the version of GHC: the second source of the GHC version, so it is required
    $bootTh = @($info.Packages.Values | Where-Object { $_.Name -eq 'ghc-boot-th' })
    if ($bootTh.Count -ne 1 -or $bootTh[0].Version -ne $ghc) {
        throw "The $platform binary runs on the runtime of GHC $ghc, but has ghc-boot-th " +
        "$(($bootTh | ForEach-Object { $_.Version }) -join ', ')"
    }

    $tag = "ghc-$ghc-release"
    $files = [ordered]@{}
    foreach ($name in $info.WiredIn) { $files[$name] = $wiredIn[$name] }
    $files['rts'] = 'rts/rts.cabal'
    foreach ($name in $files.Keys) {
        $key = "$name|ghc-$ghc"
        if ($ghcComponents.ContainsKey($key)) { $info.Packages[$key] = $ghcComponents[$key]; continue }
        $base = "https://raw.githubusercontent.com/ghc/ghc/$tag/$($files[$name])"
        $cabal = Get-Text $base -AllowMissing
        if (-not $cabal) { $cabal = Get-Text "$base.in" }
        $cabal = $cabal.Replace('@ProjectVersionMunged@', $ghc).Replace('@ProjectVersionForLib@', $forLib)
        $fields = ConvertFrom-Cabal $cabal
        foreach ($field in 'name', 'version', 'license') {
            if (-not $fields[$field] -or $fields[$field] -match '@') { throw "$tag/$($files[$name]) has no usable $field" }
        }
        if ($fields['name'] -ne $name) { throw "$tag/$($files[$name]) names the package $($fields['name'])" }
        $package = @{ Name = $name; Version = $fields['version']; Fields = $fields; Ghc = $ghc; Tag = $tag }
        $ghcComponents[$key] = $package
        $info.Packages[$key] = $package
    }
}

# --- Hackage: the .cabal file of each package at its version ---

$hackage = @{}
foreach ($platform in $platforms.Keys) {
    foreach ($package in $platforms[$platform].Packages.Values) {
        if (-not $package.ContainsKey('Fields')) { $hackage["$($package.Name)-$($package.Version)"] = $package.Name }
    }
}
Write-Host "Reading $($hackage.Count) .cabal files from Hackage"
$getText = ${function:Get-Text}.ToString()
$cabalFiles = $hackage.GetEnumerator() | ForEach-Object -ThrottleLimit 8 -Parallel {
    ${function:Get-Text} = $using:getText
    $ErrorActionPreference = 'Stop'
    [pscustomobject]@{
        Key  = $_.Key
        Text = Get-Text "https://hackage.haskell.org/package/$($_.Key)/$($_.Value).cabal"
    }
}
$cabalByKey = @{}
foreach ($file in $cabalFiles) { $cabalByKey[$file.Key] = $file.Text }
foreach ($platform in $platforms.Keys) {
    foreach ($package in $platforms[$platform].Packages.Values) {
        if ($package.ContainsKey('Fields')) { continue }
        $key = "$($package.Name)-$($package.Version)"
        if (-not $cabalByKey.ContainsKey($key)) { throw "No .cabal file was read for $key" }
        $package.Fields = ConvertFrom-Cabal $cabalByKey[$key]
        if ($package.Fields['name'] -ne $package.Name -or $package.Fields['version'] -ne $package.Version) {
            throw "The .cabal file of $key is $($package.Fields['name'])-$($package.Fields['version'])"
        }
    }
}

# --- The C libraries and the data that the binaries embed ---

$versioned = @{}
foreach ($platform in $platforms.Keys) {
    $text = $binaries[$platform]
    $lua = Get-Match $platform $text '\$LuaVersion: Lua (?<version>\d+\.\d+\.\d+)\s+(?<copyright>Copyright \(C\) [^$]*?)\s*\$'
    $zlib = Get-Match $platform $text ' inflate (?<version>\d+(?:\.\d+)+) (?<copyright>Copyright \d{4}-\d{4} [^\x00]*?)\s*\x00'
    $platforms[$platform].Lua = $lua['version']
    $platforms[$platform].Zlib = $zlib['version']
    $versioned["lua|$($lua['version'])"] = @{ Version = $lua['version']; Copyright = $lua['copyright'] }
    $versioned["zlib|$($zlib['version'])"] = @{ Version = $zlib['version']; Copyright = $zlib['copyright'] }

    # The hslua package 'lua' bundles the Lua C library, under cbits/lua-<version>
    $luaPackages = @($platforms[$platform].Packages.Values | Where-Object { $_.Name -eq 'lua' })
    if ($luaPackages.Count -ne 1) { throw "The $platform binary has $($luaPackages.Count) versions of the lua package" }
    $bundled = [regex]::Match($cabalByKey["lua-$($luaPackages[0].Version)"], 'cbits/lua-(?<version>\d+\.\d+\.\d+)/')
    if (-not $bundled.Success -or $bundled.Groups['version'].Value -ne $lua['version']) {
        throw "The $platform binary has Lua $($lua['version']), but lua $($luaPackages[0].Version) does not bundle it"
    }

    # The citation styles: default.csl of Pandoc, and the CSL locales that citeproc embeds
    $rights = @([regex]::Matches($text, '<rights license="(?<url>[^"]*)">') | ForEach-Object { $_.Groups['url'].Value } | Sort-Object -Unique)
    if ($rights.Count -ne 1 -or $rights[0] -ne 'http://creativecommons.org/licenses/by-sa/3.0/') {
        throw "The $platform binary embeds citation styles under the licenses $($rights -join ', ')"
    }
    $title = (Get-Match $platform $text '<title>(?<title>[^<]+)</title>\s*<title-short>')['title']
    if ($pandocFacts.Contains('default-csl-title') -and $pandocFacts['default-csl-title'] -ne $title) {
        throw "The binaries embed the default citation styles '$($pandocFacts['default-csl-title'])' and '$title'"
    }
    $pandocFacts['default-csl-title'] = $title
    $citeproc = @($platforms[$platform].Packages.Values | Where-Object { $_.Name -eq 'citeproc' })
    if ($citeproc.Count -ne 1 -or $cabalByKey["citeproc-$($citeproc[0].Version)"] -notmatch '(?m)^\s*(extra-source-files:\s*)?locales/\*\.xml') {
        throw "The $platform binary embeds CSL locales, but not from one citeproc that lists them"
    }
    $platforms[$platform].Citeproc = $citeproc[0].Version

    foreach ($library in $cLibraries) {
        if ($library.Evidence.ContainsKey($platform) -and -not $text.Contains($library.Evidence[$platform])) {
            throw "The $platform binary no longer carries '$($library.Evidence[$platform].Trim("`0"))' ($($library.Name))"
        }
    }
}

# --- The C libraries that come with GHC: libffi, the GMP and the MinGW-w64 runtime of Windows ---

New-Item -ItemType Directory -Force -Path $WorkFolder | Out-Null
$cVersions = @{ windows = @{}; linux = @{} }
$ghcSources = @{}
foreach ($platform in $platforms.Keys) {
    $ghc = $platforms[$platform].Ghc
    $ghcUri = "https://downloads.haskell.org/~ghc/$ghc"
    if (-not $ghcSources.ContainsKey($ghc)) {
        # The source archive: the libffi and the GMP that GHC builds in tree, and the pin of its Windows toolchain
        Write-Host "Reading the source archive of GHC $ghc"
        $sums = Get-Text "$ghcUri/SHA256SUMS"
        $source = Join-Path $WorkFolder "ghc-$ghc-src.tar.xz"
        Get-VerifiedFile $ghcUri $sums "ghc-$ghc-src.tar.xz" $source
        $list = Invoke-Tar @('-tJf', $source)
        $libffiTarball = Get-Single $list '^(?<value>[^/]+/libffi-tarballs/libffi-[^/]+\.tar\.gz)$' 'libffi tarball in the GHC source'
        $gmpVersion = Get-Single $list '/gmp-tarballs/gmp-(?<value>\d+(\.\d+)+)-nodoc\.tar\.xz$' 'GMP tarball in the GHC source'
        $win32Tarballs = Get-Single $list '^(?<value>[^/]+/mk/get-win32-tarballs\.py)$' 'mk/get-win32-tarballs.py'
        $sourceFolder = Join-Path $WorkFolder "ghc-$ghc-src"
        New-Item -ItemType Directory -Force -Path $sourceFolder | Out-Null
        Invoke-Tar @('-xJf', $source, '-C', $sourceFolder, $libffiTarball, $win32Tarballs) | Out-Null
        $libffiList = Invoke-Tar @('-tzf', (Join-Path $sourceFolder $libffiTarball))
        $libffiVersion = Get-Single $libffiList '^libffi-(?<value>\d+(\.\d+)+)/src/tramp\.c$' 'src/tramp.c in the libffi tarball of GHC'
        $tramp = (Invoke-Tar @('-xzOf', (Join-Path $sourceFolder $libffiTarball), "libffi-$libffiVersion/src/tramp.c")) -join "`n"
        $trampFormat = Get-Single @($tramp) '"(?<value>%lx-%lx[^"]*)"' 'format of /proc maps in tramp.c'
        $toolchain = Get-Single (Get-Content -LiteralPath (Join-Path $sourceFolder $win32Tarballs)) "^TARBALL_VERSION\s*=\s*'(?<value>[^']+)'" 'TARBALL_VERSION'
        $ghcSources[$ghc] = @{ Sums = $sums; Libffi = $libffiVersion; Gmp = $gmpVersion; Tramp = $trampFormat; Toolchain = $toolchain }
    }
    $source = $ghcSources[$ghc]

    if ($platform -eq 'linux') {
        # The RTS of the Linux build links the libffi of the GHC source (Alpine's has another tramp.c)
        if (-not $binaries[$platform].Contains("`0$($source.Tramp)`0")) {
            throw "The linux binary does not carry the tramp.c of libffi $($source.Libffi) of GHC $ghc ('$($source.Tramp)')"
        }
        $cVersions[$platform]['libffi'] = @{
            Version     = $source.Libffi
            Description = "The Linux binary carries the tramp.c of the libffi in the source of GHC $ghc (libffi-tarballs), not that of Alpine."
        }
        continue
    }

    # The Windows bindist of GHC, which the Windows build of Pandoc installs with ghcup
    Write-Host "Reading the Windows bindist of GHC $ghc"
    $bindistName = "ghc-$ghc-x86_64-unknown-mingw32.tar.xz"
    $bindist = Join-Path $WorkFolder $bindistName
    Get-VerifiedFile $ghcUri $source.Sums $bindistName $bindist
    $bindistFolder = Join-Path $WorkFolder "ghc-$ghc-windows"
    New-Item -ItemType Directory -Force -Path $bindistFolder | Out-Null
    Invoke-Tar @('-xJf', $bindist, '-C', $bindistFolder, '--wildcards', '*/lib/package.conf.d/*.conf',
        '*/rts-*/include/ffi.h', '*/ghc-bignum-*/include/ghc-gmp.h', '*/mingw/x86_64-w64-mingw32/lib/libmingwex.a') | Out-Null
    $confs = @(Get-ChildItem -Path $bindistFolder -Recurse -Filter '*.conf' | ForEach-Object BaseName)

    # pandoc.exe was linked with this bindist: its GHC library units are the bindist's
    $bootUnits = @(foreach ($key in $platforms[$platform].Units.Keys) {
            foreach ($id in $platforms[$platform].Units[$key]) {
                if ($id -match '^[0-9a-f]{4}$') { "$($key.Replace('|', '-'))-$id" }
            }
        })
    $missing = @($bootUnits | Where-Object { $_ -notin $confs })
    if ($bootUnits.Count -eq 0 -or $missing.Count -gt 0) {
        throw "The windows binary has GHC library units that the GHC $ghc bindist does not have: $($missing -join ', ')"
    }

    # The versions of the wired-in libraries, derived from the GHC source at its tag, are those of the bindist
    foreach ($package in @($platforms[$platform].Packages.Values | Where-Object { $_.ContainsKey('Tag') -and $_.Name -ne 'rts' })) {
        if (-not @($confs | Where-Object { $_ -match "^$([regex]::Escape($package.Name))-$([regex]::Escape($package.Version))-[0-9a-f]{4}$" })) {
            throw "The GHC $ghc bindist has no $($package.Name) $($package.Version), which its source tag gives"
        }
    }

    # libffi: the RTS links the bundled libffi (Cffi), whose ffi.h names its version
    $rtsConf = Get-Content -Raw -LiteralPath (Get-ChildItem -Path $bindistFolder -Recurse -Filter 'rts-*.conf' | Select-Object -First 1).FullName
    if ($rtsConf -notmatch '(?m)^hs-libraries:.*\bCffi\b') { throw "The rts of the GHC $ghc bindist does not link the bundled libffi" }
    $ffiHeader = Get-Content -LiteralPath (Get-ChildItem -Path $bindistFolder -Recurse -Filter 'ffi.h' | Select-Object -First 1).FullName
    $libffi = Get-Single $ffiHeader '^\s*libffi (?<value>\d+(\.\d+)+)\s*$' 'libffi version in the ffi.h of the rts'
    if ($libffi -ne $source.Libffi) { throw "The GHC $ghc bindist has libffi $libffi, its source $($source.Libffi)" }
    $cVersions[$platform]['libffi'] = @{
        Version     = $libffi
        Description = "The runtime system of GHC $ghc links the libffi of its source (libffi-tarballs), as its Windows bindist shows (Cffi, ffi.h)."
    }

    # GMP: built in tree on Windows; ghc-gmp.h is its gmp.h
    $gmpHeader = Get-Content -LiteralPath (Get-ChildItem -Path $bindistFolder -Recurse -Filter 'ghc-gmp.h' | Select-Object -First 1).FullName
    $gmp = ('MAJOR', 'MINOR', 'PATCHLEVEL' | ForEach-Object {
            $name = if ($_ -eq 'MAJOR') { '__GNU_MP_VERSION' } else { "__GNU_MP_VERSION_$_" }
            Get-Single $gmpHeader "^#define $name\s+(?<value>\d+)\s*$" $name
        }) -join '.'
    if ($gmp -ne $source.Gmp) { throw "The GHC $ghc bindist has GMP $gmp, its source $($source.Gmp)" }
    $cVersions[$platform]['gmp'] = @{
        Version     = $gmp
        Description = "The GMP that GHC $ghc builds in tree on Windows (gmp-tarballs of its source), with ghc-gmp.h of its bindist."
    }

    # The MinGW-w64 runtime: the crt package of the toolchain that the GHC source pins
    $toolchainUri = "https://downloads.haskell.org/ghc/mingw/$($source.Toolchain)/x86_64"
    $manifest = @((Get-Text "$toolchainUri/MANIFEST") -split "`r?`n")
    $crtPackage = Get-Single $manifest '^(?<value>mingw-w64-clang-x86_64-crt(-git)?-.+-any\.pkg\.tar\.zst)$' "crt package of the toolchain $($source.Toolchain)"
    $crtVersion = [regex]::Match($crtPackage, '^mingw-w64-clang-x86_64-crt(-git)?-(?<version>.+)-\d+-any\.pkg\.tar\.zst$').Groups['version'].Value
    $crtPath = Join-Path $WorkFolder $crtPackage
    Get-VerifiedFile $toolchainUri (Get-Text "$toolchainUri/SHA256SUMS") $crtPackage $crtPath
    $crtMember = Get-Single (Invoke-Tar @('--zstd', '-tf', $crtPath)) '^(?<value>.*/libmingwex\.a)$' 'libmingwex.a in the crt package'
    $crtFolder = Join-Path $WorkFolder 'crt'
    New-Item -ItemType Directory -Force -Path $crtFolder | Out-Null
    Invoke-Tar @('--zstd', '-xf', $crtPath, '-C', $crtFolder, $crtMember) | Out-Null
    $bindistMingwex = (Get-ChildItem -Path $bindistFolder -Recurse -Filter 'libmingwex.a' | Select-Object -First 1).FullName
    if ((Get-FileHash -LiteralPath (Join-Path $crtFolder $crtMember)).Hash -ne (Get-FileHash -LiteralPath $bindistMingwex).Hash) {
        throw "The libmingwex.a of the GHC $ghc bindist is not the one of $crtPackage"
    }
    $clangPattern = 'clang version \d+(\.\d+)+'
    $crtClang = @([regex]::Matches((Read-Binary $bindistMingwex), $clangPattern) | ForEach-Object Value | Sort-Object -Unique)
    $binaryClang = @([regex]::Matches($binaries[$platform], $clangPattern) | ForEach-Object Value | Sort-Object -Unique)
    if ($binaryClang.Count -eq 0 -or @($binaryClang | Where-Object { $_ -notin $crtClang }).Count -gt 0) {
        throw "pandoc.exe names $($binaryClang -join ', '), the crt of GHC $ghc $($crtClang -join ', ')"
    }
    $cVersions[$platform]['mingw-w64-runtime'] = @{
        Version     = $crtVersion
        Description = "The package $($crtPackage -replace '-any\.pkg\.tar\.zst$', '') of the Windows toolchain $($source.Toolchain) of GHC $ghc; its libmingwex.a is the bindist's, and pandoc.exe names its compiler ($($binaryClang -join ', '))."
    }
}

# --- The decoration ---

$components = [System.Collections.Generic.List[object]]::new()
$relationships = [System.Collections.Generic.List[object]]::new()
$waivers = [System.Collections.Generic.List[object]]::new()
$componentIds = @{}

# A component once, and the relationship from each archive whose binary has it
function Add-Component([string] $Platform, [System.Collections.IDictionary] $Component) {
    if (-not $componentIds.ContainsKey($Component.id)) {
        $components.Add($Component)
        $componentIds[$Component.id] = [System.Collections.Generic.HashSet[string]]::new()
    }
    if ($componentIds[$Component.id].Add($Platform)) {
        $relationships.Add([ordered]@{ from = $platforms[$Platform].Archive; type = 'contains'; to = $Component.id })
    }
}

foreach ($platform in $platforms.Keys) {
    foreach ($package in ($platforms[$platform].Packages.Values | Sort-Object { $_.Name }, { $_.Version })) {
        $name = $package.Name
        $version = $package.Version
        $fields = $package.Fields
        $license = ConvertTo-SpdxLicense "$name-$version" $fields['license']
        $concluded = $license
        $review = $reviewedLicenses[$name]
        if ($review) {
            if ($version -ne $review.Version -or $fields['license'] -ne $review.Declared) {
                throw "$name $version declares '$($fields['license'])'; the reviewed conclusion is for $name $($review.Version) " +
                "declaring '$($review.Declared)': review the license again"
            }
            $concluded = $review.License
            $review.Used = $true
        }
        $component = [ordered]@{
            id                  = Get-ComponentId $name $version
            name                = $name
            version             = $version
            kind                = 'library'
            supplier            = Get-Supplier $name $fields $(if ($name -eq 'rts') { 'https://www.haskell.org/ghc/' } else { "https://hackage.haskell.org/package/$name" })
            license             = $license
            'concluded-license' = $concluded
        }
        if ($fields['copyright']) { $component.copyright = ConvertTo-Literal $fields['copyright'] }
        $descriptions = @()
        if ($fields['synopsis']) { $descriptions += ConvertTo-Literal (($fields['synopsis'] -replace '\s+', ' ').Trim()) }
        if ($review) { $descriptions += "Concluded license reviewed: $(ConvertTo-Literal $review.Reason)" }
        if ($descriptions) { $component.description = $descriptions -join ' ' }
        $homepage = $null
        if ($fields['homepage'] -and [Uri]::TryCreate($fields['homepage'], 'Absolute', [ref]$homepage) -and $homepage.Scheme -in 'http', 'https') {
            $component.homepage = $fields['homepage']
        } else {
            $component.homepage = "https://hackage.haskell.org/package/$name"
        }
        if ($name -eq 'rts') {
            $component.download = "https://downloads.haskell.org/ghc/$($package.Ghc)/ghc-$($package.Ghc)-src.tar.xz"
            $component.source = 'https://gitlab.haskell.org/ghc/ghc'
            $component.homepage = 'https://www.haskell.org/ghc/'
            $component.purl = "pkg:github/ghc/ghc@$($package.Tag)#rts"
            $component.description = "The runtime system of GHC $($package.Ghc)."
        } else {
            $component.download = "https://hackage.haskell.org/package/$name-$version/$name-$version.tar.gz"
            if ($fields['x-repository'] -match '^(https?|git)://[^\s/?#:@][^\s]*$') { $component.source = $fields['x-repository'] }
            $component.purl = "pkg:hackage/$name@$version"
        }
        $component.linkage = 'static'
        $component.'dependencies-complete' = $false
        Add-Component $platform $component
    }

    # The CSL locales of citeproc
    $citeproc = $platforms[$platform].Citeproc
    $id = "csl-locales--$($citeproc.Replace('.', '-'))"
    if (-not $componentIds.ContainsKey($id)) {
        $components.Add([ordered]@{
                id                      = $id
                name                    = 'CSL locales'
                version                 = $citeproc
                kind                    = 'data'
                supplier                = [ordered]@{ organization = 'Citation Style Language'; url = 'https://citationstyles.org/' }
                manufacturer            = [ordered]@{ organization = 'Citation Style Language'; url = 'https://citationstyles.org/' }
                license                 = 'CC-BY-SA-3.0'
                'concluded-license'     = 'CC-BY-SA-3.0'
                description             = "The locale files of the Citation Style Language that citeproc $citeproc embeds."
                source                  = 'https://github.com/citation-style-language/locales'
                purl                    = "pkg:hackage/citeproc@$citeproc#locales"
                linkage                 = 'embedded-source'
                'dependencies-complete' = $true
            })
        $componentIds[$id] = [System.Collections.Generic.HashSet[string]]::new()
        $relationships.Add([ordered]@{ from = Get-ComponentId 'citeproc' $citeproc; type = 'contains'; to = $id })
    }

    # Lua and zlib, with their versions
    $lua = $versioned["lua|$($platforms[$platform].Lua)"]
    Add-Component $platform ([ordered]@{
            id                      = "lua--$($lua.Version.Replace('.', '-'))"
            name                    = 'Lua'
            version                 = $lua.Version
            kind                    = 'library'
            supplier                = [ordered]@{ organization = 'Lua.org, PUC-Rio'; url = 'https://www.lua.org/' }
            license                 = 'MIT'
            'concluded-license'     = 'MIT'
            copyright               = $lua.Copyright
            description             = 'The Lua interpreter, which the Hackage package lua bundles and builds into the binary.'
            homepage                = 'https://www.lua.org/'
            download                = "https://www.lua.org/ftp/lua-$($lua.Version).tar.gz"
            purl                    = "pkg:generic/lua@$($lua.Version)"
            cpe                     = "cpe:2.3:a:lua:lua:$($lua.Version):*:*:*:*:*:*:*"
            linkage                 = 'static'
            'dependencies-complete' = $true
        })
    $zlib = $versioned["zlib|$($platforms[$platform].Zlib)"]
    Add-Component $platform ([ordered]@{
            id                      = "zlib--$($zlib.Version.Replace('.', '-'))"
            name                    = 'zlib'
            version                 = $zlib.Version
            kind                    = 'library'
            supplier                = [ordered]@{ organization = 'Jean-loup Gailly and Mark Adler'; url = 'https://zlib.net/' }
            license                 = 'Zlib'
            'concluded-license'     = 'Zlib'
            copyright               = $zlib.Copyright
            description             = 'The zlib C library, from the Hackage package zlib-clib (the cabal.project of Pandoc sets +bundled-c-zlib for the zlib package).'
            homepage                = 'https://zlib.net/'
            purl                    = "pkg:generic/zlib@$($zlib.Version)"
            cpe                     = "cpe:2.3:a:zlib:zlib:$($zlib.Version):*:*:*:*:*:*:*"
            linkage                 = 'static'
            'dependencies-complete' = $true
        })

    # The C libraries, with the version that what built them gives, or none
    foreach ($library in ($cLibraries | Where-Object { $_.Evidence.ContainsKey($platform) })) {
        $known = $cVersions[$platform][$library.Id]
        $id = if ($known) { "$($library.Id)--$($known.Version.Replace('.', '-'))" } else { $library.Id }
        $component = [ordered]@{ id = $id; name = $library.Name }
        if ($known) { $component.version = $known.Version }
        $component.kind = 'library'
        $component.supplier = $library.Supplier
        $component.license = $library.License
        $component.'concluded-license' = $library.License
        if ($library.ContainsKey('LicenseText')) { $component.'license-text' = $library.LicenseText }
        if ($library.ContainsKey('Copyright')) { $component.copyright = $library.Copyright }
        $component.description = if ($known) {
            $sources = @($platforms.Keys | ForEach-Object { $cVersions[$_][$library.Id] } |
                    Where-Object { $_ -and $_.Version -eq $known.Version } | ForEach-Object Description | Select-Object -Unique)
            (@($library.Description) + $sources) -join ' '
        } else {
            "$($library.Description) The $((Get-Culture).TextInfo.ToTitleCase($platform)) binary records no version of it, and its build environment is not pinned."
        }
        $component.homepage = $library.Homepage
        $component.purl = if ($known) { "$($library.Purl)@$($known.Version)" } else { $library.Purl }
        if ($known -and $library.ContainsKey('Cpe')) { $component.cpe = $library.Cpe -f $known.Version }
        $component.linkage = 'static'
        $component.'dependencies-complete' = $true
        if (-not $known -and -not $componentIds.ContainsKey($id)) {
            $waivers.Add([ordered]@{
                    rule      = 'SBM7003'
                    component = $id
                    reason    = "The $((Get-Culture).TextInfo.ToTitleCase($platform)) binary of Pandoc links $($library.Name) statically but records no version of it, and the Alpine image of its build is not pinned."
                })
        }
        Add-Component $platform $component
    }
}

foreach ($name in $reviewedLicenses.Keys) {
    if (-not $reviewedLicenses[$name].Used) { throw "The binaries no longer link $name, whose license was reviewed: remove the review" }
}

$document = [ordered]@{
    schema        = 'sbommark-decoration/1'
    components    = $components
    relationships = $relationships
    waivers       = $waivers
}
$document | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $Decoration -Encoding utf8NoBOM

foreach ($platform in $platforms.Keys) {
    $suffix = if ($platform -eq 'windows') { 'win' } else { 'linux' }
    $pandocFacts["ghc-version-$suffix"] = $platforms[$platform].Ghc
    $pandocFacts["lua-version-$suffix"] = $platforms[$platform].Lua
    $pandocFacts["zlib-version-$suffix"] = $platforms[$platform].Zlib
    $pandocFacts["haskell-packages-$suffix"] = [string]$platforms[$platform].Packages.Count
    foreach ($library in $cVersions[$platform].Keys) { $pandocFacts["$library-version-$suffix"] = $cVersions[$platform][$library].Version }
}
$pandocFacts | ConvertTo-Json | Set-Content -LiteralPath $Facts -Encoding utf8NoBOM
$pandocFacts | Format-Table -AutoSize | Out-String | Write-Host

# The summary: the packages of each platform, and their licenses
foreach ($platform in $platforms.Keys) {
    Write-Host "$platform links $($componentIds.Values | Where-Object { $_.Contains($platform) } | Measure-Object | Select-Object -ExpandProperty Count) components"
}
$components | Group-Object { $_.'concluded-license' } | Sort-Object Count -Descending |
    ForEach-Object { '{0,4}  {1}' -f $_.Count, $_.Name } | Write-Host
