[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('dev', 'sit', 'e2e')]
    [string]$SourceEnv,

    [Parameter(Mandatory = $true)]
    [ValidateSet('sit', 'e2e', 'prod')]
    [string]$TargetEnv
)

$ErrorActionPreference = 'Stop'
$promotionOrder = @('dev', 'sit', 'e2e', 'prod')
$sourceIndex = [Array]::IndexOf($promotionOrder, $SourceEnv)
if ($sourceIndex -lt 0 -or $sourceIndex -ge ($promotionOrder.Length - 1) -or
    $promotionOrder[$sourceIndex + 1] -ne $TargetEnv) {
    throw 'Only dev -> sit -> e2e -> prod promotions are allowed.'
}

$branch = (& git branch --show-current).Trim()
if ($LASTEXITCODE -ne 0) {
    throw 'Unable to determine the current Git branch.'
}
if ($branch -ne 'main') {
    throw "Start from main before promoting (current branch: $branch)."
}
& git diff --quiet
if ($LASTEXITCODE -ne 0) {
    throw 'The worktree has uncommitted changes. Commit or stash them before promoting.'
}
& git diff --cached --quiet
if ($LASTEXITCODE -ne 0) {
    throw 'The index has staged changes. Commit or unstage them before promoting.'
}

$applicationSetPath = Join-Path (Get-Location) 'argocd\applicationset.yaml'
$sourceValuesPath = Join-Path (Get-Location) "environments\$SourceEnv\values.yaml"
$targetValuesPath = Join-Path (Get-Location) "environments\$TargetEnv\values.yaml"
foreach ($path in @($applicationSetPath, $sourceValuesPath, $targetValuesPath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Required file not found: $path"
    }
}

$targetClusterMatches = [regex]::Matches(
    [System.IO.File]::ReadAllText($targetValuesPath),
    '(?m)^[ \t]*defaultClusterId:[ \t]*"([^"]+)"\r?$'
)
if ($targetClusterMatches.Count -ne 1) {
    throw "Expected exactly one defaultClusterId for $TargetEnv."
}
$targetClusterId = $targetClusterMatches[0].Groups[1].Value
$sourceValues = [System.IO.File]::ReadAllText($sourceValuesPath)
$clusterPattern = [regex]::new(
    '(?m)^([ \t]*defaultClusterId:[ \t]*")[^"]+("\r?$)'
)
if ($clusterPattern.Matches($sourceValues).Count -ne 1) {
    throw "Expected exactly one defaultClusterId for $SourceEnv."
}
$sourceValues = $clusterPattern.Replace(
    $sourceValues,
    [System.Text.RegularExpressions.MatchEvaluator]{
        param($match)
        $match.Groups[1].Value + $targetClusterId + $match.Groups[2].Value
    },
    1
)

$text = [System.IO.File]::ReadAllText($applicationSetPath)
$sourcePattern = [regex]::new(
    '(?ms)^          - env: ' + [regex]::Escape($SourceEnv) +
    '\r?\n(?<body>.*?)(?=^          - env: |\z)'
)
$sourceMatches = $sourcePattern.Matches($text)
if ($sourceMatches.Count -ne 1) {
    throw "Expected exactly one $SourceEnv entry in argocd\applicationset.yaml."
}
$versionMatch = [regex]::Match(
    $sourceMatches[0].Groups['body'].Value,
    '(?m)^            chartVersion: "([^"]+)"\r?$'
)
if (-not $versionMatch.Success) {
    throw "Missing chartVersion for $SourceEnv."
}
$sourceVersion = $versionMatch.Groups[1].Value

$targetPattern = [regex]::new(
    '(?ms)^          - env: ' + [regex]::Escape($TargetEnv) +
    '\r?\n(?<body>.*?)(?=^          - env: |\z)'
)
$targetMatches = $targetPattern.Matches($text)
if ($targetMatches.Count -ne 1) {
    throw "Expected exactly one $TargetEnv entry in argocd\applicationset.yaml."
}
$targetBody = $targetMatches[0].Groups['body'].Value
$targetVersionPattern = [regex]::new(
    '(?m)(^            chartVersion: ")[^"]+("\r?$)'
)
if ($targetVersionPattern.Matches($targetBody).Count -ne 1) {
    throw "Expected exactly one chartVersion for $TargetEnv."
}
$updatedBody = $targetVersionPattern.Replace(
    $targetBody,
    ('${1}' + $sourceVersion + '${2}'),
    1
)
$bodyGroup = $targetMatches[0].Groups['body']
$text = $text.Substring(0, $bodyGroup.Index) +
    $updatedBody +
    $text.Substring($bodyGroup.Index + $bodyGroup.Length)

$branchName = 'promote/{0}-to-{1}-{2}' -f $SourceEnv, $TargetEnv,
    (Get-Date -Format 'yyyyMMdd-HHmmss')
& git switch -c $branchName
if ($LASTEXITCODE -ne 0) {
    throw "Unable to create branch $branchName."
}

[System.IO.File]::WriteAllText(
    $targetValuesPath,
    $sourceValues,
    [System.Text.UTF8Encoding]::new($false)
)
[System.IO.File]::WriteAllText(
    $applicationSetPath,
    $text,
    [System.Text.UTF8Encoding]::new($false)
)
& git add -- $applicationSetPath $targetValuesPath
if ($LASTEXITCODE -ne 0) {
    throw 'Unable to stage promotion files.'
}
& git commit -m "Promote $SourceEnv to $TargetEnv"
if ($LASTEXITCODE -ne 0) {
    throw 'Unable to commit promotion.'
}

Write-Host "Promotion committed on branch $branchName."
Write-Host "Push it with: git push -u origin $branchName"
