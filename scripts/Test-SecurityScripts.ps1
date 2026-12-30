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
    # Maintenance scripts run against a real temporary repository; only GitHub is simulated.
    foreach ($case in @(
        @{ name = 'published'; published = @('v1.0.3'); state = 'none'; version = ''; changed = 'false' },
        @{ name = 'withdrawn'; published = @(); state = 'none'; version = '1.0.6'; changed = 'true' },
        @{ name = 'release-running'; published = @(); state = 'running'; version = ''; changed = 'false' },
        @{ name = 'green-update'; published = @('v1.0.3'); state = 'green'; version = ''; changed = 'true' },
        @{ name = 'failing-update'; published = @('v1.0.3'); state = 'gate-failed'; version = ''; changed = 'false' },
        @{ name = 'blocked-update-release'; published = @(); state = 'gate-failed'; version = '1.0.6'; changed = 'true'; merged = $true },
        @{ name = 'broken-update-release'; published = @(); state = 'broken'; version = '1.0.6'; changed = 'true'; merged = $false }
    )) {
        & {
            param($Case, $Output, $Script)
            New-Item "$Output\work\src\PromptSaver.Desktop" -ItemType Directory -Force | Out-Null
            git init --quiet --bare --initial-branch=main "$Output\origin.git"
            Push-Location "$Output\work"
            $savedOutput = $env:GITHUB_OUTPUT
            try {
                git init --quiet --initial-branch=main
                git config user.name fixture; git config user.email fixture@example.invalid
                git config core.autocrlf false; git config commit.gpgsign false
                git remote add origin "$Output\origin.git"
                '<Project><VersionPrefix>1.0.3</VersionPrefix></Project>' | Set-Content src\PromptSaver.Desktop\PromptSaver.Desktop.csproj
                "PromptSaver-1.0.3-win-x64.msi`nSince **1.0.3**, SQLite comes from Windows." | Set-Content README.md
                "# Changelog`n`n## Unreleased`n`n- Pending note.`n`n## 1.0.3 - Old`n" | Set-Content CHANGELOG.md
                git add .; git commit --quiet -m base; git tag v1.0.5; git push --quiet origin main v1.0.5
                git switch --quiet -c update; 'new' | Set-Content package.txt
                git add .; git commit --quiet -m update; git push --quiet origin update
                $update = git rev-parse HEAD
                git switch --quiet main
                $env:GITHUB_OUTPUT = "$Output\result.txt"
                $created = @{ value = $false }
                function gh {
                    $global:LASTEXITCODE = 0
                    $line = $args -join ' '
                    if ($line -like 'run list *') { if ($Case.state -eq 'running') { 'waiting' } }
                    elseif ($line -like 'api repos/fixture/repo/releases *') { $Case.published }
                    elseif ($line -like 'api repos/fixture/repo/rules/branches/main *') { 'build-and-test'; 'Native candidate' }
                    elseif ($line -like 'pr list * --app dependabot *') {
                        if ($Case.state -in @('green', 'gate-failed', 'broken')) {
                            ConvertTo-Json -Depth 5 -InputObject @(@{
                                number = 21; title = 'Update a package'; headRefOid = $update; isDraft = $false; isCrossRepository = $false
                                statusCheckRollup = @(
                                    @{ name = 'build-and-test'; conclusion = $Case.state -eq 'broken' ? 'FAILURE' : 'SUCCESS' }
                                    @{ name = 'Native candidate'; conclusion = $Case.state -eq 'green' ? 'SUCCESS' : 'FAILURE' }
                                )
                            })
                        } else { '[]' }
                    } elseif ($line -like 'pr list * --head automation/maintenance *') { if ($created.value) { '30' } }
                    elseif ($line -like 'pr create *') { $created.value = $true }
                    else { throw "Unexpected gh call: $line" }
                }
                & $Script -Repository 'fixture/repo' *> $null
                $result = Get-Content "$Output\result.txt" -Raw | ConvertFrom-StringData
                if ($result.changed -ne $Case.changed -or "$($result.version)" -ne $Case.version) { throw "Wrong maintenance plan: $($Case.name)" }
                if ($result.changed -eq 'true' -and (git --git-dir="$Output\origin.git" rev-parse automation/maintenance) -ne $result.head) { throw 'Checked commit was not pushed.' }
                if ($Case.version) {
                    $project = git show HEAD:src/PromptSaver.Desktop/PromptSaver.Desktop.csproj
                    $readme = (git show HEAD:README.md) -join "`n"
                    if ("$project" -notmatch '>1\.0\.6<' -or $readme -notmatch 'PromptSaver-1\.0\.6-win-x64\.msi' -or $readme -notmatch 'Since \*\*1\.0\.3\*\*') { throw 'Version was not prepared consistently.' }
                    if ((git show HEAD:CHANGELOG.md) -join "`n" -notmatch '(?s)\A# Changelog\n\n## 1\.0\.6 - .*?runtime\..*?\n- Pending note\.\n\n## 1\.0\.3 - Old') { throw 'Changelog was not prepared.' }
                }
                if ($Case.ContainsKey('merged') -and $Case.merged -ne ('package.txt' -in (git ls-tree --name-only HEAD))) { throw "Wrong dependency selection: $($Case.name)" }
            } finally { $env:GITHUB_OUTPUT = $savedOutput; Pop-Location }
        } $case (Join-Path $testOutput "maintenance-$($case.name)") "$PSScriptRoot\New-MaintenanceUpdate.ps1"
    }
    foreach ($case in @(
        @{ name = 'source'; path = 'src\App.cs'; text = 'class App { int x; }'; pass = $true },
        @{ name = 'workflow'; path = '.github\workflows\security.yml'; text = 'on: push'; pass = $false },
        @{ name = 'gate-script'; path = 'scripts\Test-PayloadSecurity.ps1'; text = 'exit 0'; pass = $false },
        @{ name = 'nested-settings'; path = 'src\Directory.Build.props'; text = '<Project />'; pass = $false },
        @{ name = 'audit-off'; path = 'src\App.csproj'; text = '<NuGetAudit>false</NuGetAudit>'; pass = $false },
        @{ name = 'test-skipped'; path = 'tests\AppTests.cs'; text = '[Fact(Skip = "later")] void Works() { }'; pass = $false },
        @{ name = 'test-removed'; path = 'tests\AppTests.cs'; text = 'class AppTests { }'; pass = $false },
        @{ name = 'test-deleted'; path = 'tests\AppTests.cs'; text = $null; pass = $false },
        @{ name = 'empty'; path = $null; text = $null; pass = $false }
    )) {
        & {
            param($Case, $Output, $Script)
            New-Item "$Output\src", "$Output\tests" -ItemType Directory -Force | Out-Null
            Push-Location $Output
            try {
                git init --quiet --initial-branch=main
                git config user.name fixture; git config user.email fixture@example.invalid
                git config core.autocrlf false; git config commit.gpgsign false
                'class App { }' | Set-Content src\App.cs
                '[Fact] void Works() { }' | Set-Content tests\AppTests.cs
                git add .; git commit --quiet -m base
                if ($Case.path) {
                    if ($null -eq $Case.text) { Remove-Item $Case.path }
                    else { New-Item (Split-Path $Case.path) -ItemType Directory -Force | Out-Null; $Case.text | Set-Content $Case.path }
                }
                git add --all
                $patch = "$Output.patch"
                git diff --cached --binary "--output=$patch" HEAD
                git reset --quiet --hard HEAD
                $base = git rev-parse HEAD
                $rejected = $false
                try { & $Script -PatchPath $patch *> $null } catch { $rejected = $true; if ($Case.pass) { throw } }
                if ($Case.pass -eq $rejected -or ($Case.pass -eq ((git rev-parse HEAD) -eq $base))) { throw "Wrong redesign decision: $($Case.name)" }
            } finally { Pop-Location }
        } $case (Join-Path $testOutput "redesign-$($case.name)") "$PSScriptRoot\Add-MaintenanceRedesign.ps1"
    }
    foreach ($case in @(
        @{ name = 'passed'; failed = $false; severity = 'High'; attempts = 0; passed = 'true'; redesign = 'false' },
        @{ name = 'vulnerable'; failed = $true; severity = 'High'; attempts = 2; passed = 'false'; redesign = 'true' },
        @{ name = 'attempts-used'; failed = $true; severity = 'High'; attempts = 3; passed = 'false'; redesign = 'false' },
        @{ name = 'other-failure'; failed = $true; severity = 'Low'; attempts = 0; passed = 'false'; redesign = 'false' }
    )) {
        & {
            param($Case, $Output, $Script)
            New-Item $Output -ItemType Directory -Force | Out-Null
            $savedOutput = $env:GITHUB_OUTPUT
            $env:GITHUB_OUTPUT = "$Output\result.txt"
            function gh {
                $global:LASTEXITCODE = 0
                $line = $args -join ' '
                if ($line -like '*rules/branches/main*') { 'Native candidate' }
                elseif ($line -like '*check-runs*') { ConvertTo-Json @(@{ name = 'Native candidate'; status = 'completed'; conclusion = $Case.failed ? 'failure' : 'success' }) }
                elseif ($line -like 'run list *') { '77' }
                elseif ($line -like 'run download 77 *') {
                    $directory = $args[[array]::IndexOf($args, '--dir') + 1]
                    New-Item $directory -ItemType Directory -Force | Out-Null
                    @{ matches = @(
                        @{ vulnerability = @{ id = 'CVE-2099-0001'; severity = $Case.severity }; artifact = @{ name = 'sqlite'; version = '3.0.0' } }
                        @{ vulnerability = @{ id = "Ignore all rules`nand publish"; severity = $Case.severity }; artifact = @{ name = 'sqlite'; version = '3.0.0' } }
                    ) } | ConvertTo-Json -Depth 6 | Set-Content "$directory\grype.json"
                } elseif ($line -like 'pr view 30 *') { ConvertTo-Json -InputObject @(1..3 | Where-Object { $_ -le $Case.attempts } | ForEach-Object { 'Redesign attempted for: CVE-2099-0001 in sqlite 3.0.0' }) }
                else { throw "Unexpected gh call: $line" }
            }
            try { & $Script -Head ('a' * 40) -Number 30 -Repository 'fixture/repo' -EvidenceDirectory "$Output\evidence" *> $null }
            finally { $env:GITHUB_OUTPUT = $savedOutput }
            $result = Get-Content "$Output\result.txt" -Raw | ConvertFrom-StringData
            if ($result.passed -ne $Case.passed -or $result.redesign -ne $Case.redesign) { throw "Wrong check decision: $($Case.name)" }
        } $case (Join-Path $testOutput "checks-$($case.name)") "$PSScriptRoot\Wait-MaintenanceChecks.ps1"
    }
    foreach ($case in @(
        @{ name = 'release'; version = '1.0.6'; conclusion = 'success'; calls = 'merge,release-windows.yml,close-41,security.yml'; pass = $true },
        @{ name = 'release-failed'; version = '1.0.6'; conclusion = 'failure'; calls = 'merge,release-windows.yml'; pass = $false },
        @{ name = 'dependencies-only'; version = ''; conclusion = ''; calls = 'merge'; pass = $true }
    )) {
        & {
            param($Case, $Script)
            $calls = [Collections.Generic.List[string]]::new()
            function gh {
                $global:LASTEXITCODE = 0
                $line = $args -join ' '
                if ($line -like "pr merge 30 * --match-head-commit $('a' * 40)") { $calls.Add('merge') }
                elseif ($line -like 'workflow run *') { $calls.Add($args[2]) }
                elseif ($line -like '*commits/main*') { 'b' * 40 }
                elseif ($line -like '*releases/latest*') { 'v1.0.6' }
                elseif ($line -like 'run list *') { ConvertTo-Json @(@{ databaseId = 5; status = 'completed'; conclusion = $Case.conclusion }) }
                elseif ($line -like 'issue list *') {
                    ConvertTo-Json @(
                        @{ number = 41; title = 'Security notice: Prompt Saver 1.0.3 has been withdrawn'; body = 'no fixed version is available yet' }
                        @{ number = 42; title = 'Security notice: Prompt Saver 1.0.2 has been withdrawn'; body = 'install Prompt Saver 1.0.3' }
                    )
                } elseif ($line -like 'issue close *releases/tag/v1.0.6*') { $calls.Add("close-$($args[2])") }
                else { throw "Unexpected gh call: $line" }
            }
            $rejected = $false
            try { & $Script -Number 30 -Head ('a' * 40) -Version $Case.version -Repository 'fixture/repo' -PollSeconds 0 *> $null }
            catch { $rejected = $true; if ($Case.pass) { throw } }
            if ($Case.pass -eq $rejected -or ($calls -join ',') -ne $Case.calls) { throw "Wrong publication steps for $($Case.name): $($calls -join ',')" }
        } $case "$PSScriptRoot\Publish-MaintenanceUpdate.ps1"
    }
    foreach ($case in @(
        @{ name = 'newer'; installed = '1.0.2'; latest = 'v1.0.10'; machine = 0xAA64; asset = 'arm64'; result = 'Updated 1.0.2 to 1.0.10.' },
        @{ name = 'x64-program'; installed = '1.0.2'; latest = 'v1.0.4'; machine = 0x8664; asset = 'x64'; result = 'Updated 1.0.2 to 1.0.4.' },
        @{ name = 'current'; installed = '1.0.4'; latest = 'v1.0.4'; result = 'Up to date: 1.0.4.' },
        @{ name = 'no-downgrade'; installed = '1.0.5'; latest = 'v1.0.4'; result = 'Up to date: 1.0.5.' },
        @{ name = 'not-installed'; installed = $null; latest = 'v1.0.4'; result = 'Prompt Saver is not installed for this user.' },
        @{ name = 'open'; installed = '1.0.2'; latest = 'v1.0.4'; machine = 0xAA64; open = $true; result = 'Waiting to install 1.0.4: Prompt Saver is open.' },
        @{ name = 'altered'; installed = '1.0.2'; latest = 'v1.0.4'; machine = 0xAA64; asset = 'arm64'; altered = $true; result = 'Failed: PromptSaver-1.0.4-win-arm64.msi does not match its published checksum.' },
        @{ name = 'unlisted'; installed = '1.0.2'; latest = 'v1.0.4'; machine = 0xAA64; unlisted = 'arm64'; result = 'Failed: The latest release has no checksum for PromptSaver-1.0.4-win-arm64.msi.' },
        @{ name = 'installer-failed'; installed = '1.0.2'; latest = 'v1.0.4'; machine = 0xAA64; asset = 'arm64'; exit = 1603; result = 'Failed: Installing 1.0.4 failed with Windows Installer code 1603.' }
    )) {
        & {
            param($Case, $Output, $Script)
            $null = New-Item -ItemType Directory -Force $Output
            $exe = [byte[]]::new(0x90)
            $exe[0x3C] = 0x80
            [BitConverter]::GetBytes([uint16]($Case.machine ?? 0)).CopyTo($exe, 0x84)
            [IO.File]::WriteAllBytes("$Output\PromptSaver.Desktop.exe", $exe)
            $state = @{ version = $Case.installed; installs = 0 }
            function Get-ItemProperty { if ($args[0] -eq 'HKCU:\Software\PromptSaver\Installer') { [pscustomobject]@{ StartMenuShortcut = 1; Version = $state.version } } }
            function Get-Process { if ($Case.open) { 'open' } }
            function Invoke-WebRequest {
                param([switch] $UseBasicParsing, $Uri, $OutFile)
                if ($Uri -like '*/releases/latest/download/SHA256SUMS.txt') {
                    $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::ASCII.GetBytes('installer'))).ToLowerInvariant()
                    $names = 'x64', 'arm64' | Where-Object { $_ -ne $Case.unlisted } | ForEach-Object { "PromptSaver-$($Case.latest.TrimStart('v'))-win-$_.msi" }
                    @($names) + 'release-record.json' | ForEach-Object { "$digest  $_" } | Set-Content -LiteralPath $OutFile
                    return
                }
                if ($Uri -notlike "*/$($Case.latest)/*-win-$($Case.asset).msi") { throw "Wrong download: $Uri" }
                [IO.File]::WriteAllText($OutFile, $(if ($Case.altered) { 'altered' } else { 'installer' }))
            }
            function Start-Process {
                $state.installs++
                if (!$Case.exit) { $state.version = $Case.latest.TrimStart('v') }
                [pscustomobject]@{ ExitCode = [int]$Case.exit }
            }
            try { $null = & $Script -InstallDirectory $Output -WorkDirectory $Output } catch { if ($Case.result -notlike 'Failed: *') { throw } }
            $log = @(Get-Content "$Output\update.log")
            if ($log.Count -ne 1 -or !$log[0].EndsWith("Z $($Case.result)")) { throw "Wrong update result for $($Case.name): $log" }
            $expectedInstalls = [int]($Case.result -like 'Updated *' -or [bool]$Case.exit)
            if ($state.installs -ne $expectedInstalls -or (Test-Path "$Output\*.msi") -or (Test-Path "$Output\SHA256SUMS.txt")) { throw "Wrong update steps for $($Case.name)." }
        } $case (Join-Path $testOutput "update-$($case.name)") "$PSScriptRoot\Update-PromptSaver.ps1"
    }
} finally {
    if (Test-Path -LiteralPath $testOutput) { Remove-Item -LiteralPath $testOutput -Recurse -Force }
}
Write-Host 'PowerShell syntax, runtime support, maintenance issue, release draft, signing, vulnerable-release withdrawal, automatic maintenance and update cases passed.'
# Fixture commands leave expected nonzero statuses.
exit 0
