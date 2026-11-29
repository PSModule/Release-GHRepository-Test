#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Prepare', 'Verify')]
    [string] $Stage
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'ReleaseInventory.psm1')

if ($env:GITHUB_REPOSITORY -cne 'PSModule/Release-GHRepository-Test' -or
    $env:GITHUB_EVENT_NAME -cnotin @('pull_request', 'push') -or
    $env:GITHUB_SHA -cnotmatch '^[0-9a-f]{40}$') {
    throw 'This suite runs only for PRs and pushes in PSModule/Release-GHRepository-Test.'
}

function Get-GitHubCollection {
    <#
    .SYNOPSIS
    Reads every page and distinguishes an empty collection from a failed read.
    #>
    param([string] $Resource)

    $response = gh api --paginate --slurp "${Resource}?per_page=100"
    if ($LASTEXITCODE -ne 0) { throw "GitHub API read failed for [$Resource]." }

    $pages = ConvertFrom-Json -InputObject ($response -join "`n") -AsHashtable -NoEnumerate
    if ($pages -isnot [array] -or $pages.Count -eq 0) {
        throw "GitHub returned no inventory pages for [$Resource]."
    }
    foreach ($page in $pages) {
        if ($page -isnot [array]) { throw "GitHub returned an invalid page for [$Resource]." }
        $page
    }
}

function Get-ReleaseInventory {
    <#
    .SYNOPSIS
    Reads the tag targets and release identities needed to verify a fixture run.
    #>
    @{
        tags     = @(
            Get-GitHubCollection -Resource "repos/$env:GITHUB_REPOSITORY/tags" | ForEach-Object {
                @{ name = $_.name; sha = $_.commit.sha }
            }
        )
        releases = @(
            Get-GitHubCollection -Resource "repos/$env:GITHUB_REPOSITORY/releases" | ForEach-Object {
                @{ tag = $_.tag_name; id = $_.id; draft = $_.draft; prerelease = $_.prerelease }
            }
        )
    }
}

$scenario = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'Scenario.txt') -Raw).Trim()
if ($scenario -cnotin @('idle', 'preview', 'staged', 'one-step', 'configured-default', 'missing-decision', 'skip', 'ci-failure')) {
    throw "Unknown release fixture scenario [$scenario]."
}

if ($Stage -ceq 'Prepare') {
    $before = Get-ReleaseInventoryFingerprint -Inventory (Get-ReleaseInventory)
    $defaultBump = if ($scenario -ceq 'configured-default') { 'patch' } else { 'none' }
    $whatIf = if ($scenario -cin @('idle', 'preview')) { 'true' } else { 'false' }
    Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value @(
        "scenario=$scenario"
        "before=$before"
        "defaultBump=$defaultBump"
        "whatIf=$whatIf"
    )
    return
}

$isPush = $env:GITHUB_EVENT_NAME -ceq 'push'
$eventPayload = Get-Content -LiteralPath $env:GITHUB_EVENT_PATH -Raw | ConvertFrom-Json -AsHashtable
$report = [ordered]@{
    schema       = 1
    scenario     = $scenario
    event        = $env:GITHUB_EVENT_NAME
    activity     = $eventPayload.action
    source       = $env:GITHUB_SHA
    head         = $eventPayload.pull_request.head.sha
    run          = "$env:GITHUB_SERVER_URL/$env:GITHUB_REPOSITORY/actions/runs/$env:GITHUB_RUN_ID"
    attempt      = $env:GITHUB_RUN_ATTEMPT
    plan         = $env:FIXTURE_PLAN
    decision     = $env:FIXTURE_DECISION
    bumpSource   = $env:FIXTURE_BUMP_SOURCE
    version      = $env:FIXTURE_VERSION
    ci           = $env:FIXTURE_CI
    testedSource = $env:FIXTURE_TESTED_SHA
    publish      = $env:FIXTURE_PUBLISH
    tag          = $null
    verified     = $false
}

try {
    $expectMissing = $scenario -ceq 'missing-decision'
    $expectSkip = $scenario -cin @('idle', 'skip')
    $expectFailure = $isPush -and $scenario -ceq 'ci-failure'
    $expectPublish = $isPush -and -not ($expectMissing -or $expectSkip -or $expectFailure)

    $planResult = if ($expectMissing) { 'failure' } else { 'success' }
    if ($report.plan -cne $planResult -or $env:FIXTURE_CALCULATE -cne $planResult) {
        throw "Expected the Calculate step and Plan job to report [$planResult]."
    }
    if ($expectMissing -or $expectSkip) {
        $expectedDecision = if ($expectMissing) { '' } else { 'skip' }
        if ($report.decision -cne $expectedDecision -or $report.version -or $env:FIXTURE_HAS_PLAN -cne 'false') {
            throw 'A missing or skipped decision must not supply a version or plan.'
        }
    } else {
        $expectedSource = if ($scenario -ceq 'configured-default') { 'ActionInput' } else { 'release:patch' }
        if ($report.decision -cne 'release' -or $report.bumpSource -cne $expectedSource -or
            -not $report.version -or $env:FIXTURE_HAS_PLAN -cne 'true') {
            throw "Expected Calculate to supply a version and plan from [$expectedSource]."
        }
    }

    $ciResult = if ($expectFailure) { 'failure' } else { 'success' }
    $faultResult = if ($expectFailure) { 'failure' } else { 'skipped' }
    if ($report.ci -cne $ciResult -or $env:FIXTURE_FAULT -cne $faultResult -or $report.testedSource -cne $report.source) {
        throw "Expected CI [$ciResult] and the intentional fault [$faultResult] at [$($report.source)]."
    }

    $publishResult = if ($expectPublish) { 'success' } else { 'skipped' }
    if ($report.publish -cne $publishResult) {
        throw "Expected Publish to report [$publishResult]."
    }

    $expectedTag = if ($expectPublish -and $scenario -cne 'preview') {
        if ($report.version -cnotmatch '^[0-9]+\.[0-9]+\.[0-9]+$') {
            throw "Expected a stable version for publication, not [$($report.version)]."
        }
        "v$($report.version)"
    }
    Assert-ReleaseInventory -Before $env:FIXTURE_BEFORE -After (Get-ReleaseInventory) -Source $report.source -ExpectedTag $expectedTag
    $report.tag = $expectedTag
    $report.verified = $true
} finally {
    $body = @('<!-- release-fixture-result -->', '```json', (ConvertTo-Json $report -Compress), '```') -join "`n"
    Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $body

    $pullRequest = $eventPayload.pull_request.number
    if ($isPush -and $scenario -cne 'idle') {
        $mergedPullRequests = @(
            Get-GitHubCollection -Resource "repos/$env:GITHUB_REPOSITORY/commits/$env:GITHUB_SHA/pulls" |
                Where-Object {
                    $_.merged_at -and $_.merge_commit_sha -ceq $env:GITHUB_SHA -and
                    $_.head.repo.full_name -ceq $env:GITHUB_REPOSITORY -and $_.base.ref -ceq 'main'
                }
        )
        if ($mergedPullRequests.Count -ne 1) { throw 'Expected one merged fixture PR at the pushed commit.' }
        $pullRequest = $mergedPullRequests[0].number
    }
    if ($pullRequest) {
        gh api --method POST "repos/$env:GITHUB_REPOSITORY/issues/$pullRequest/comments" -f "body=$body" --silent
        if ($LASTEXITCODE -ne 0) { throw "Could not report the fixture result on PR [$pullRequest]." }
    }
}
