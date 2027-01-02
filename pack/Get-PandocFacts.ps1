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
    - the libraries that ship with GHC and state their version ('text-2.1.3-6dfe'), the same way;
    - the wired-in libraries (base, ghc-prim, ...) and the runtime system, whose unit ids state no version: one
      component for the runtime and the wired-in libraries of the GHC that the binary states, with the GHC version
      that 'pandoc +RTS --info' reports in the probe jobs, which the ghc-boot-th unit of the binary must confirm.
    On Windows, cabal shortens the names of the store to 14 characters and their versions to 8 ('ansi-terminal_'),
    so a shortened name is matched with the full names of the other binary; a name that no full name explains fails.

    The C libraries are found by text that only their code carries; the versions of Lua and zlib come from the
    version strings that the binaries carry. The binaries state no version of GMP, libffi, musl or the MinGW-w64
    runtime, so those components have none, with a recorded waiver of the NTIA version rule: what upstream does not
    state is recorded as a gap, not deduced.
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

#>
param(
    [Parameter(Mandatory)] [string] $WindowsBinary,
    [Parameter(Mandatory)] [string] $LinuxBinary,
    [Parameter(Mandatory)] [string] $PandocVersion,
    [Parameter(Mandatory)] [string] $GhcVersionWindows,
    [Parameter(Mandatory)] [string] $GhcVersionLinux,
    [Parameter(Mandatory)] [string] $Facts,
    [Parameter(Mandatory)] [string] $Decoration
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

# The wired-in libraries of GHC, whose unit ids state no version
$wiredIn = 'base', 'ghc-prim', 'ghc-internal', 'ghc-bignum', 'template-haskell'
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

# The C libraries that the binaries link statically, each found by text that only its code carries. The binaries do
# not state their versions; Lua and zlib, which do, follow apart.
$cLibraries = @(
    @{
        Id          = 'gmp'
        Name        = 'GNU Multiple Precision Arithmetic Library'
        Supplier    = [ordered]@{ organization = 'The GMP project'; url = 'https://gmplib.org/' }
        License     = 'LGPL-3.0-or-later OR GPL-2.0-or-later'
        Homepage    = 'https://gmplib.org/'
        Purl        = 'pkg:generic/gmp'
        Evidence    = @{ windows = 'GNU MP: Cannot allocate memory'; linux = 'GNU MP: Cannot allocate memory' }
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
        Description = 'The C library of the Linux binary, linked statically.'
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
        Description = 'The C runtime startup code and libraries of the MinGW-w64 toolchain, linked statically. Parts of the runtime carry further notices (COPYING.MinGW-w64-runtime.txt of the mingw-w64 sources).'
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
function Get-Text([string] $Uri) {
    for ($attempt = 1; ; $attempt++) {
        try {
            $response = Invoke-WebRequest -Uri $Uri -SkipHttpErrorCheck -UseBasicParsing
            if ($response.StatusCode -eq 200) {
                if ($response.Content -is [byte[]]) { return [System.Text.Encoding]::UTF8.GetString($response.Content) }
                return [string]$response.Content
            }
            $failure = "status $($response.StatusCode)"
        } catch {
            $failure = $_.Exception.Message
        }
        if ($attempt -ge 4) { throw "GET $Uri failed: $failure" }
        Write-Host "GET $Uri failed ($failure); retrying"
        Start-Sleep -Seconds (5 * $attempt)
    }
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
    '\x00(?<name>' + (($wiredIn | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')(?=[\x00:])',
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
# pandoc-cli builds the executable; only a binary that keeps the strings of its executable unit names it (the Linux
# binary is stripped), so at least one binary must
if (-not $pandocUnits.ContainsKey('pandoc-cli')) { throw 'Neither binary has a unit of pandoc-cli' }
foreach ($name in 'pandoc-cli', 'pandoc-lua-engine', 'pandoc-server') { $pandocFacts["$name-version"] = $pandocUnits[$name] }

# --- GHC: the runtime system and the wired-in libraries, of the GHC that the binary states ---

foreach ($platform in $platforms.Keys) {
    $info = $platforms[$platform]
    $ghc = $info.Ghc
    if ($ghc -notmatch '^\d+(\.\d+)+$') { throw "Unexpected GHC version '$ghc'" }

    # ghc-boot-th has the version of GHC: the binary's own statement of the GHC that the probe reports
    $bootTh = @($info.Packages.Values | Where-Object { $_.Name -eq 'ghc-boot-th' })
    if ($bootTh.Count -ne 1 -or $bootTh[0].Version -ne $ghc) {
        throw "The $platform binary runs on the runtime of GHC $ghc, but has ghc-boot-th " +
        "$(($bootTh | ForEach-Object { $_.Version }) -join ', ')"
    }
}
# --- Hackage: the .cabal file of each package at its version ---

$hackage = @{}
foreach ($platform in $platforms.Keys) {
    foreach ($package in $platforms[$platform].Packages.Values) {
        $hackage["$($package.Name)-$($package.Version)"] = $package.Name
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
            supplier            = Get-Supplier $name $fields "https://hackage.haskell.org/package/$name"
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
        $component.download = "https://hackage.haskell.org/package/$name-$version/$name-$version.tar.gz"
        if ($fields['x-repository'] -match '^(https?|git)://[^\s/?#:@][^\s]*$') { $component.source = $fields['x-repository'] }
        $component.purl = "pkg:hackage/$name@$version"
        $component.linkage = 'static'
        $component.'dependencies-complete' = $false
        Add-Component $platform $component
    }

    # The runtime system and the wired-in libraries: the binary names them without versions, so they are one
    # component with the version of the GHC that the binary states
    $ghc = $platforms[$platform].Ghc
    $parts = @($platforms.Keys | Where-Object { $platforms[$_].Ghc -eq $ghc } | ForEach-Object { $platforms[$_].WiredIn } | Sort-Object -Unique)
    Add-Component $platform ([ordered]@{
            id                      = "ghc-runtime--$($ghc.Replace('.', '-'))"
            name                    = 'GHC runtime system and wired-in libraries'
            version                 = $ghc
            kind                    = 'library'
            supplier                = [ordered]@{ organization = 'The GHC Team'; url = 'https://www.haskell.org/ghc/' }
            license                 = 'BSD-3-Clause'
            'concluded-license'     = 'BSD-3-Clause'
            description             = "The runtime system (rts) and the wired-in libraries $($parts -join ', ') of GHC $ghc. The binary names these libraries without their versions; the version is the one of GHC, which its runtime system reports (+RTS --info) and its ghc-boot-th unit states."
            homepage                = 'https://www.haskell.org/ghc/'
            source                  = 'https://gitlab.haskell.org/ghc/ghc'
            purl                    = "pkg:generic/ghc@$ghc"
            linkage                 = 'static'
            'dependencies-complete' = $false
        })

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

    # The C libraries, whose versions the binaries do not state
    foreach ($library in ($cLibraries | Where-Object { $_.Evidence.ContainsKey($platform) })) {
        $id = $library.Id
        $component = [ordered]@{ id = $id; name = $library.Name }
        $component.kind = 'library'
        $component.supplier = $library.Supplier
        $component.license = $library.License
        $component.'concluded-license' = $library.License
        if ($library.ContainsKey('LicenseText')) { $component.'license-text' = $library.LicenseText }
        if ($library.ContainsKey('Copyright')) { $component.copyright = $library.Copyright }
        $component.description = "$($library.Description) The upstream binaries do not state its version."
        $component.homepage = $library.Homepage
        $component.purl = $library.Purl
        $component.linkage = 'static'
        $component.'dependencies-complete' = $true
        if (-not $componentIds.ContainsKey($id)) {
            $waivers.Add([ordered]@{
                    rule      = 'SBM7003'
                    component = $id
                    reason    = "The upstream Pandoc binaries link $($library.Name) statically but do not state its version."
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
}
$pandocFacts | ConvertTo-Json | Set-Content -LiteralPath $Facts -Encoding utf8NoBOM
$pandocFacts | Format-Table -AutoSize | Out-String | Write-Host

# The summary: the packages of each platform, and their licenses
foreach ($platform in $platforms.Keys) {
    Write-Host "$platform links $($componentIds.Values | Where-Object { $_.Contains($platform) } | Measure-Object | Select-Object -ExpandProperty Count) components"
}
$components | Group-Object { $_.'concluded-license' } | Sort-Object Count -Descending |
    ForEach-Object { '{0,4}  {1}' -f $_.Count, $_.Name } | Write-Host
