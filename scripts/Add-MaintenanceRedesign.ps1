[CmdletBinding()]
param([Parameter(Mandatory)][string] $PatchPath)
# Applies an AI-written patch only when it stays away from the workflows, scripts and settings that judge it.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$patch = Get-Item -LiteralPath $PatchPath
if (!$patch.Length) { throw 'The redesign produced no change.' }
if ($patch.Length -gt 2MB) { throw 'The redesign is too large to accept automatically.' }
git apply --index --whitespace=nowarn $patch.FullName
$changes = @(git -c core.quotePath=false diff --cached --no-renames --raw --abbrev=40)
foreach ($change in $changes) {
    if ($change -notmatch '^:(\d{6}) (\d{6}) \S+ \S+ ([AMDT])\t(.+)$') { throw "Unexpected change: $change" }
    $mode, $kind, $path = $Matches[2], $Matches[3], $Matches[4]
    $allowed = $path -cmatch '^(src|tests|packaging)/[^"]+$' -or $path -cin @('Directory.Packages.props', 'PromptSaver.sln', 'README.md', 'CHANGELOG.md')
    $settings = (Split-Path $path -Leaf) -match '^(Directory\.Build\..*|Directory\.Solution\..*|nuget\.config|global\.json|\.editorconfig|\.globalconfig|\.git.*|\.grype.*|\.syft.*|.*\.vex\.json)$'
    if (!$allowed -or $settings) { throw "The redesign may not change $path." }
    if ($kind -eq 'T' -or ($kind -ne 'D' -and $mode -ne '100644')) { throw "The redesign may not change the file type of $path." }
    if ($kind -eq 'D' -and $path -like 'tests/*') { throw "The redesign may not delete the test file $path." }
}
$added = @(git diff --cached --unified=0 | Where-Object { $_ -match '^\+(?!\+\+ )' })
$blocked = $added | Where-Object { $_ -match 'NuGetAudit|NoWarn|WarningsNotAsErrors|TreatWarningsAsErrors|VersionPrefix|#pragma\s+warning|SuppressMessage|\bSkip(Unless|When)?\s*=|Assert\.Skip' }
if ($blocked) { throw "The redesign may not weaken checks: $($blocked[0])" }
$count = { param($Lines) @($Lines | Where-Object { $_ -match '\[(Fact|Theory)\b' }).Count }
$removed = @(git diff --cached --unified=0 -- tests | Where-Object { $_ -match '^-(?!-- )' })
if ((& $count $removed) -gt (& $count $added)) { throw 'The redesign may not reduce the number of tests.' }
git commit --quiet -m 'Redesign around a vulnerability with no fix'