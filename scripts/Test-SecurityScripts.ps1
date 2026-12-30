[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
foreach ($file in Get-ChildItem $PSScriptRoot -Filter *.ps1 -File) {
    $tokens = $null
    $errors = $null
    [void][Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw "$($file.Name): $($errors -join '; ')" }
}
$testOutput = Join-Path $root "artifacts\security-script-tests-$([guid]::NewGuid().ToString('N'))"
try {
    foreach ($case in @(
        @{ phase = 'active'; eol = '2999-01-01'; runtime = '10.0.16'; pass = $true },
        @{ phase = 'maintenance'; eol = '2999-01-01'; runtime = '10.0.17'; pass = $true },
        @{ phase = 'eol'; eol = '2999-01-01'; runtime = '10.0.16'; pass = $false },
        @{ phase = 'active'; eol = '2000-01-01'; runtime = '10.0.16'; pass = $false },
        @{ phase = 'active'; eol = '2999-01-01'; runtime = 'bad; command'; pass = $false }
    )) {
        & {
            param($Case, $Output, $Script)
            function Invoke-WebRequest {
                @{
                    Content = @{
                        'support-phase' = $Case.phase
                        'eol-date' = $Case.eol
                        'latest-runtime' = $Case.runtime
                    } | ConvertTo-Json
                    Headers = @{}
                    BaseResponse = @{ RequestMessage = @{ RequestUri = [uri]'https://example.invalid/releases.json' } }
                }
            }
            $savedOutput = $env:GITHUB_OUTPUT
            $env:GITHUB_OUTPUT = $null
            $rejected = $false
            try {
                $version = & $Script -OutputDirectory $Output
                if ($version -ne $Case.runtime) { throw 'Incorrect runtime resolution.' }
            } catch {
                $rejected = $true
                if ($Case.pass) { throw }
            } finally { $env:GITHUB_OUTPUT = $savedOutput }
            if (!$Case.pass -and !$rejected) { throw 'Unsafe runtime metadata was accepted.' }
        } $case $testOutput "$PSScriptRoot\Get-SupportedRuntime.ps1"
    }
    foreach ($case in @(
        @{ login = 'app/github-actions'; bot = $true; state = 'OPEN'; result = 'failure'; operations = 'list,edit' },
        @{ login = 'github-actions[bot]'; bot = $true; state = 'CLOSED'; result = 'failure'; operations = 'list,reopen,edit' },
        @{ login = 'app/github-actions'; bot = $true; state = 'OPEN'; result = 'success'; operations = 'list,close' },
        @{ login = 'app/github-actions'; bot = $false; state = 'OPEN'; result = 'failure'; operations = 'list,create' },
        @{ login = 'unrelated-bot'; bot = $true; state = 'OPEN'; result = 'failure'; operations = 'list,create' }
    )) {
        & {
            param($Case, $Script)
            $issueOperations = [Collections.Generic.List[string]]::new()
            function gh {
                $issueOperations.Add($args[1])
                $global:LASTEXITCODE = 0
                if ($args[1] -eq 'list') {
                    @(@{
                        number = 6; title = 'Security maintenance requires attention'; state = $Case.state
                        author = @{ login = $Case.login; is_bot = $Case.bot }
                    }) | ConvertTo-Json -Depth 10 -AsArray
                }
            }
            & $Script -Results (@{ source = @{ result = $Case.result } } | ConvertTo-Json)
            if (($issueOperations -join ',') -ne $Case.operations) { throw 'Maintenance issue deduplication regression.' }
        } $case "$PSScriptRoot\Sync-SecurityIssue.ps1"
    }
    $releaseWorkflow = Get-Content "$root\.github\workflows\release-windows.yml" -Raw
    $versionStep = [regex]::Match($releaseWorkflow, '(?ms)^          \$version =.*?(?=^      - name: Audit source)').Value
    if (!$versionStep) { throw 'Cannot locate protected version step for wrapper regression.' }
    $versionStep = $versionStep -replace '(?m)^          ', ''
    foreach ($case in @(
        @{ name = 'absent-tag'; tagExit = 1; ghExit = 0; expected = 0 },
        @{ name = 'existing-tag'; tagExit = 0; ghExit = 0; expected = 1 },
        @{ name = 'tag-error'; tagExit = 128; ghExit = 0; expected = 1 },
        @{ name = 'github-error'; tagExit = 1; ghExit = 1; expected = 1 }
    )) {
        $preamble = @'
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[xml] $project = Get-Content .\src\PromptSaver.Desktop\PromptSaver.Desktop.csproj
$env:REQUESTED_VERSION = [string]$project.Project.PropertyGroup.VersionPrefix
$env:GITHUB_SHA = 'fixture-main'
function gh { $global:LASTEXITCODE = $fixtureGhExit; if (!$fixtureGhExit) { 'v0.0.0' } }
function git {
    if ($args[0] -eq 'rev-parse') { $global:LASTEXITCODE = 0; 'fixture-main' }
    else { $global:LASTEXITCODE = $fixtureTagExit }
}
'@
        $child = "`$fixtureTagExit = $($case.tagExit)`n`$fixtureGhExit = $($case.ghExit)`n" +
            "`$env:GITHUB_OUTPUT = '$testOutput\version-$($case.name).txt'`n" +
            $preamble + "`n" + $versionStep +
            "`nif (Test-Path variable:\LASTEXITCODE) { exit `$LASTEXITCODE }"
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($child))
        Push-Location $root
        try {
            & (Join-Path $PSHOME 'pwsh.exe') -NoLogo -NoProfile -NonInteractive -EncodedCommand $encoded *> "$testOutput\version-$($case.name).log"
            if ($LASTEXITCODE -ne $case.expected) { throw "Protected version wrapper regression: $($case.name)" }
        } finally { Pop-Location }
    }
    foreach ($case in @('exact', 'missing', 'duplicate', 'wrong-target', 'published', 'changed-readback', 'github-error')) {
        & {
            param($Case, $Script)
            $source = 'a' * 40
            $draft = @{ id = 777; draft = $true; tag_name = 'v1.0.1'; target_commitish = $source; assets = @() }
            $entries = @($draft)
            switch ($Case) {
                'missing' { $entries = @() }
                'duplicate' { $entries = @($draft, $draft) }
                'wrong-target' { $draft.target_commitish = 'b' * 40 }
                'published' { $draft.draft = $false }
            }
            $calls = [Collections.Generic.List[string]]::new()
            function gh {
                $calls.Add($args[1])
                $global:LASTEXITCODE = 0
                if ($Case -eq 'github-error') { $global:LASTEXITCODE = 1; return }
                if ($args[1] -eq 'repos/fixture/repo/releases?per_page=100') {
                    $entriesJson = ConvertTo-Json -InputObject $entries -Depth 10 -Compress
                    "[[],$entriesJson]"
                } elseif ($args[1] -eq 'repos/fixture/repo/releases/777') {
                    if ($Case -eq 'changed-readback') { $draft.target_commitish = 'b' * 40 }
                    $draft | ConvertTo-Json -Depth 10
                } else { throw 'Draft readback must use the discovered numeric release ID, not the unpublished tag endpoint.' }
            }
            $rejected = $false
            try {
                $release = & $Script -Version '1.0.1' -SourceCommit $source -Repository 'fixture/repo'
                if ($release.id -ne 777 -or $calls.Count -ne 2) { throw 'Incorrect release-draft discovery.' }
            } catch {
                $rejected = $true
                if ($Case -eq 'exact') { throw }
            }
            if ($Case -ne 'exact' -and !$rejected) { throw "Unsafe draft accepted: $Case" }
        } $case "$PSScriptRoot\Get-ReleaseDraft.ps1"
    }
    foreach ($case in @(
        @{ policy = 'Unsigned'; status = 'NotSigned'; timestamp = $false; matching = $true; pass = $true },
        @{ policy = 'Unsigned'; status = 'UnknownError'; timestamp = $false; matching = $true; pass = $false },
        @{ policy = 'Signed'; status = 'NotSigned'; timestamp = $false; matching = $true; pass = $false },
        @{ policy = 'Signed'; status = 'Valid'; timestamp = $true; matching = $true; pass = $true },
        @{ policy = 'Signed'; status = 'Valid'; timestamp = $false; matching = $true; pass = $false },
        @{ policy = 'Signed'; status = 'Valid'; timestamp = $true; matching = $false; pass = $false }
    )) {
        & {
            param($Case, $Script)
            function Get-AuthenticodeSignature {
                @{
                    Status = $Case.status
                    TimeStamperCertificate = $(if ($Case.timestamp) { @{ Thumbprint = 'timestamp' } })
                    SignerCertificate = @{ Thumbprint = $(if ($Case.matching -or $args[0] -eq 'fixture.msi') { 'same' } else { 'different' }) }
                }
            }
            $rejected = $false
            try {
                $evidence = & $Script -Installer 'fixture.msi' -Executable 'fixture.exe' -Policy $Case.policy
                if ($evidence.policy -ne $Case.policy) { throw 'Incorrect signing evidence.' }
            } catch {
                $rejected = $true
                if ($Case.pass) { throw }
            }
            if (!$Case.pass -and !$rejected) { throw 'Unsafe signing mode downgrade or invalid signature accepted.' }
        } $case "$PSScriptRoot\Get-ReleaseSignatureEvidence.ps1"
    }
    $evidence = Join-Path $testOutput 'evidence\released-security-evidence-win-x64'
    New-Item $evidence -ItemType Directory -Force | Out-Null
    @{ matches = @(
        @{ vulnerability = @{ id = 'CVE-2099-0001'; severity = 'High'; fix = @{ versions = @('2.0') } }; artifact = @{ name = 'fixture'; version = '1.0' } },
        @{ vulnerability = @{ id = 'CVE-2099-0002'; severity = 'Low'; fix = @{ versions = @() } }; artifact = @{ name = 'fixture'; version = '1.0' } }
    ) } | ConvertTo-Json -Depth 10 | Set-Content "$evidence\grype.json"
    & {
        param($Script, $Evidence)
        $bodies = [Collections.Generic.List[string]]::new()
        function gh {
            $global:LASTEXITCODE = 0
            if ($args[1] -eq 'list') { '[]' } else { $bodies.Add($args[[array]::IndexOf($args, '--body') + 1]) }
        }
        & $Script -Results '{"released":{"result":"failure"}}' -EvidenceDirectory $Evidence
        if ($bodies.Count -ne 1 -or $bodies[0] -notmatch 'CVE-2099-0001 \(High\): fixture 1\.0, fixed in 2\.0' -or $bodies[0] -match 'CVE-2099-0002') {
            throw 'Maintenance issue must name only the blocking advisories.'
        }
    } "$PSScriptRoot\Sync-SecurityIssue.ps1" (Join-Path $testOutput 'evidence')
    foreach ($case in @(
        @{ unpublished = $true; expected = 'create' },
        @{ unpublished = $false; expected = '' }
    )) {
        & {
            param($Case, $Script, $Evidence)
            New-Item $Evidence -ItemType Directory -Force | Out-Null
            if ($Case.unpublished) { '{}' | Set-Content "$Evidence\no-release.json" }
            $actions = [Collections.Generic.List[string]]::new()
            function gh {
                $global:LASTEXITCODE = 0
                if ($args[1] -eq 'list') { '[]' } else { $actions.Add($args[1]) }
            }
            & $Script -Results '{"released":{"result":"success"}}' -EvidenceDirectory $Evidence
            if (($actions -join ',') -ne $Case.expected) { throw 'The maintenance issue must stay open while nothing is published.' }
        } $case "$PSScriptRoot\Sync-SecurityIssue.ps1" (Join-Path $testOutput "unpublished-$($case.unpublished)")
    }
    foreach ($case in @(@{ name = 'none-published'; exit = 0; pass = $true }, @{ name = 'github-error'; exit = 1; pass = $false })) {
        & {
            param($Case, $Script, $Output)
            function gh {
                if ($args[1] -notlike '*/releases') { throw 'Nothing to download.' }
                $global:LASTEXITCODE = $Case.exit
            }
            $rejected = $false
            try { & $Script -RuntimeIdentifier win-x64 -OutputDirectory $Output *> $null } catch { $rejected = $true; if ($Case.pass) { throw } }
            if ($rejected -eq $Case.pass -or (Test-Path "$Output\no-release.json") -ne $Case.pass) { throw "Unsafe published-release discovery: $($Case.name)" }
        } $case "$PSScriptRoot\Test-LatestRelease.ps1" (Join-Path $testOutput "latest-$($case.name)")
    }
    $grypeFixture = Join-Path $testOutput 'grype-fixture.ps1'
    @'
# FIXTURE_GRYPE_EXIT applies to 1.0.2; FIXTURE_GRYPE_LATEST_EXIT to the newer 1.0.10.
$status = [int]$(if ($args[0] -like '*1.0.10*') { $env:FIXTURE_GRYPE_LATEST_EXIT } else { $env:FIXTURE_GRYPE_EXIT })
$severity = if ($status -eq 2) { 'High' } else { 'Low' }
@{ matches = @(@{ vulnerability = @{ id = 'CVE-2099-0001'; severity = $severity } }) } | ConvertTo-Json -Depth 5 |
    Set-Content $args[[array]::IndexOf($args, '--file') + 1]
exit $status
'@ | Set-Content $grypeFixture
    foreach ($case in @(
        @{ name = 'vulnerable'; grype = 2; pass = $true; mutations = 'issue-create,draft' },
        @{ name = 'draft-refused'; grype = 2; pass = $true; mutations = 'issue-create,draft,delete' },
        @{ name = 'already-noticed'; grype = 2; pass = $true; mutations = 'draft' },
        @{ name = 'spoofed-notice'; grype = 2; pass = $true; mutations = 'issue-create,draft' },
        @{ name = 'clean'; grype = 0; pass = $true; mutations = '' },
        @{ name = 'scanner-error'; grype = 1; pass = $false; mutations = '' },
        @{ name = 'missing-sbom'; grype = 2; pass = $false; mutations = '' },
        @{ name = 'changed-sbom'; grype = 2; pass = $false; mutations = '' },
        @{ name = 'latest-unfixable'; grype = 0; latest = 2; pass = $true; mutations = 'issue-create,draft-latest' },
        @{ name = 'all-unfixable'; grype = 2; latest = 2; pass = $true; mutations = 'issue-create,draft,issue-create,draft-latest' },
        @{ name = 'latest-scan-error'; grype = 2; latest = 1; pass = $false; mutations = 'issue-create,draft' },
        @{ name = 'notice-failed'; grype = 2; pass = $false; mutations = 'issue-create' }
    )) {
        & {
            param($Case, $Script, $Grype, $Output)
            $sbomPath = "$Output-source.json"
            Set-Content $sbomPath 'fixture-sbom'
            $digest = if ($Case.name -eq 'changed-sbom') { "sha256:$('0' * 64)" } else { "sha256:$((Get-FileHash $sbomPath).Hash.ToLowerInvariant())" }
            $state = @{ published = $true; latest = $true }
            $mutations = [Collections.Generic.List[string]]::new()
            $old = @{ id = 11; draft = $false; prerelease = $false; tag_name = 'v1.0.2'; assets = @(
                foreach ($rid in @('win-x64', 'win-arm64')) {
                    if ($Case.name -ne 'missing-sbom') { @{ name = "PromptSaver-1.0.2-$rid.cdx.json"; digest = $digest } }
                    @{ name = "PromptSaver-1.0.2-$rid.msi"; digest = $digest }
                }
            ) }
            $new = @{ id = 12; draft = $false; prerelease = $false; tag_name = 'v1.0.10'; assets = @(
                foreach ($rid in @('win-x64', 'win-arm64')) {
                    @{ name = "PromptSaver-1.0.10-$rid.cdx.json"; digest = "sha256:$((Get-FileHash $sbomPath).Hash.ToLowerInvariant())" }
                    @{ name = "PromptSaver-1.0.10-$rid.msi"; digest = $digest }
                }
            ) }
            function gh {
                $global:LASTEXITCODE = 0
                $line = $args -join ' '
                if ($line -like 'api repos/fixture/repo/releases[?]per_page=100*') {
                    $entries = @(if ($state.published) { $old }; if ($state.latest) { $new })
                    "[$(ConvertTo-Json -InputObject $entries -Depth 10)]"
                } elseif ($line -like 'release download v1.0.*') {
                    $name = $args[[array]::IndexOf($args, '--pattern') + 1]
                    Copy-Item $sbomPath (Join-Path $args[[array]::IndexOf($args, '--dir') + 1] $name)
                } elseif ($line -like 'issue list *') {
                    if ($Case.name -in @('already-noticed', 'spoofed-notice')) {
                        ConvertTo-Json -Depth 5 -InputObject @(@{
                            number = 1; title = 'Security notice: Prompt Saver 1.0.2 has been withdrawn'
                            author = @{ login = 'app/github-actions'; is_bot = $Case.name -eq 'already-noticed' }
                        })
                    } else { '[]' }
                } elseif ($line -like 'issue create *') {
                    $mutations.Add('issue-create')
                    $advice = if ($Case.latest) { 'no fixed version is available yet' } else { 'releases/tag/v1\.0\.10' }
                    if ($line -notmatch 'CVE-2099-0001' -or $line -notmatch $advice -or $line -notmatch 'win-arm64\.msi') { throw 'Incomplete security notice.' }
                    if ($Case.name -eq 'notice-failed') { $global:LASTEXITCODE = 1 }
                } elseif ($line -like 'api -X PATCH repos/fixture/repo/releases/11 *') {
                    $mutations.Add('draft')
                    if ($Case.name -eq 'draft-refused') { $global:LASTEXITCODE = 1 } else { $state.published = $false; 'true' }
                } elseif ($line -like 'api -X PATCH repos/fixture/repo/releases/12 *') {
                    $mutations.Add('draft-latest')
                    $state.latest = $false; 'true'
                } elseif ($line -eq 'api -X DELETE repos/fixture/repo/releases/11') {
                    $mutations.Add('delete')
                    $state.published = $false
                } else { throw "Unexpected gh call: $line" }
            }
            $savedExit = $env:FIXTURE_GRYPE_EXIT
            $env:FIXTURE_GRYPE_EXIT = $Case.grype
            $env:FIXTURE_GRYPE_LATEST_EXIT = [int]$Case.latest
            $rejected = $false
            try { & $Script -Repository 'fixture/repo' -OutputDirectory $Output -GrypePath $Grype *> $null }
            catch {
                $rejected = $true
                if ($Case.pass) { throw }
            } finally { $env:FIXTURE_GRYPE_EXIT = $savedExit; $env:FIXTURE_GRYPE_LATEST_EXIT = $null }
            if (!$Case.pass -and !$rejected) { throw "Withdrawal error was hidden: $($Case.name)" }
            if (($mutations -join ',') -ne $Case.mutations) { throw "Unexpected withdrawal actions for $($Case.name): $($mutations -join ',')" }
        } $case "$PSScriptRoot\Remove-VulnerableReleases.ps1" $grypeFixture (Join-Path $testOutput "withdrawal-$($case.name)")
    }
} finally {
    if (Test-Path -LiteralPath $testOutput) { Remove-Item -LiteralPath $testOutput -Recurse -Force }
}
Write-Host 'PowerShell syntax, runtime support, maintenance issue, release draft, signing and vulnerable-release withdrawal cases passed.'
# Fixture commands leave expected nonzero statuses.
exit 0
