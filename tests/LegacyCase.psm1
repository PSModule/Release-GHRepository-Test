$script:LegacyRepository = 'PSModule/Release-GHRepository-Test-Legacy'
$script:LegacyCandidate = '750abed0ecab02394554b610dc3aa191e75e3248'

function Get-LegacyFixtureCase {
    <#
    .SYNOPSIS
    Validates a merged Shelly legacy fixture pull request and returns its case.

    .DESCRIPTION
    Accepts only the one-step case for the pinned legacy candidate. Any other input throws, so a
    caller cannot publish from an ordinary, forked, unverified or widened pull request.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $EventPayload,

        [Parameter(Mandatory)]
        [string] $Repository,

        [Parameter(Mandatory)]
        [long] $RepositoryId,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Commit,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.IDictionary[]] $CommitFiles,

        [Parameter(Mandatory)]
        [string] $HeadCase,

        [Parameter(Mandatory)]
        [string] $SquashCase
    )

    if ($Repository -cne $script:LegacyRepository) {
        throw "Only [$script:LegacyRepository] can publish a legacy fixture."
    }
    $pullRequest = $EventPayload.pull_request
    if ($EventPayload.action -cne 'closed' -or $pullRequest -isnot [System.Collections.IDictionary] -or
        $pullRequest.merged -isnot [bool] -or -not $pullRequest.merged -or $pullRequest.base.ref -cne 'main') {
        throw 'The legacy fixture requires a merged pull request closed into main.'
    }
    if ($RepositoryId -le 0 -or $pullRequest.base.repo.id -ne $RepositoryId -or $pullRequest.head.repo.id -ne $RepositoryId -or
        $pullRequest.base.repo.full_name -cne $Repository -or $pullRequest.head.repo.full_name -cne $Repository) {
        throw 'The pull request head and base must be the same legacy repository, by name and numeric ID.'
    }
    if ($pullRequest.user.id -ne 314722336 -or $pullRequest.user.login -cne 'psmodule-s-shelly[bot]') {
        throw 'Only Shelly can open a legacy fixture case.'
    }

    $caseRef = [regex]::Match([string] $pullRequest.head.ref, '\Arelease-fixture/([1-9][0-9]*-[1-9][0-9]*)\z')
    $squash = [string] $pullRequest.merge_commit_sha
    $head = [string] $pullRequest.head.sha
    if (-not $caseRef.Success -or $pullRequest.number -le 0 -or $squash -cnotmatch '\A[0-9a-f]{40}\z' -or
        $head -cnotmatch '\A[0-9a-f]{40}\z') {
        throw 'The case pull request must identify its run, attempt, number, head SHA and squash SHA.'
    }
    $caseId = $caseRef.Groups[1].Value

    if ($pullRequest.labels -isnot [array]) { throw 'GitHub did not return labels for the pull request.' }
    $labels = @($pullRequest.labels | ForEach-Object { $_.name })
    $releaseLabels = @($labels | Where-Object { $_ -like 'release:*' })
    if ($releaseLabels.Count -ne 1 -or $releaseLabels[0] -cne 'release:patch' -or $labels -contains 'NoRelease') {
        throw 'The legacy fixture requires exactly the [release:patch] release label.'
    }

    if ($Commit.sha -cne $squash -or @($Commit.parents).Count -ne 1 -or $Commit.commit.verification.verified -ne $true) {
        throw 'The merge commit must be one verified squash commit with a single parent.'
    }
    $casePath = "tests/cases/$caseId.json"
    if ($CommitFiles.Count -ne 1 -or $CommitFiles[0].filename -cne $casePath -or $CommitFiles[0].status -cne 'added') {
        throw "The squash commit must add only [$casePath]."
    }

    if ($HeadCase -cne $SquashCase) { throw 'The case file differs between the PR head and the squash commit.' }
    $case = ConvertFrom-Json -InputObject $SquashCase -AsHashtable -NoEnumerate
    if ($case -isnot [System.Collections.IDictionary] -or $case.Count -ne 2 -or $case.scenario -cne 'one-step' -or
        $case.candidate -cne $script:LegacyCandidate) {
        throw "The case file must be the one-step scenario pinned to [$script:LegacyCandidate]."
    }

    [PSCustomObject]@{
        Id          = $caseId
        Scenario    = $case.scenario
        Candidate   = $case.candidate
        PullRequest = [int] $pullRequest.number
        Head        = $head
        Source      = $squash
    }
}

function Assert-LegacyPublicationReady {
    <#
    .SYNOPSIS
    Verifies that main is still the squash commit and that no release or tag exists yet.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $MainSha,

        [Parameter(Mandatory)]
        [string] $Source,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Inventory
    )

    if ($MainSha -cne $Source) { throw "Main moved from [$Source] to [$MainSha]. Do not publish." }
    if (@($Inventory.tags).Count -ne 0 -or @($Inventory.releases).Count -ne 0) {
        throw 'The legacy repository must have no release or tag before publication.'
    }
}

function Get-LegacyObservedTag {
    <#
    .SYNOPSIS
    Returns the one stable tag that publication added, after checking the whole inventory.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string] $Source,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $After
    )

    $tags = @($After.tags)
    $releases = @($After.releases)
    if ($tags.Count -ne 1 -or $releases.Count -ne 1) {
        throw "Expected exactly one new tag and one new release, found [$($tags.Count)] and [$($releases.Count)]."
    }
    $name = [string] $tags[0].name
    if ($name -cnotmatch '\Av[0-9]+\.[0-9]+\.[0-9]+\z' -or $tags[0].sha -cne $Source) {
        throw "Expected one stable tag at the squash commit [$Source], found [$name]."
    }
    if ($releases[0].tag -cne $name -or $releases[0].id -le 0 -or
        $releases[0].draft -ne $false -or $releases[0].prerelease -ne $false) {
        throw "Expected one stable release for [$name]."
    }
    $name
}

Export-ModuleMember -Function Get-LegacyFixtureCase, Assert-LegacyPublicationReady, Get-LegacyObservedTag
