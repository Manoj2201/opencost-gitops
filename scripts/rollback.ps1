[CmdletBinding()]
param(
    [ValidateRange(1, 50)]
    [int]$Count = 10
)

$ErrorActionPreference = 'Stop'
$branch = (& git branch --show-current).Trim()
if ($LASTEXITCODE -ne 0) {
    throw 'Unable to determine the current Git branch.'
}
if ($branch -ne 'main') {
    throw "Switch to main before reverting a promotion (current branch: $branch)."
}
& git diff --quiet
if ($LASTEXITCODE -ne 0) {
    throw 'The worktree has uncommitted changes. Commit or stash them before reverting.'
}
& git diff --cached --quiet
if ($LASTEXITCODE -ne 0) {
    throw 'The index has staged changes. Commit or unstage them before reverting.'
}

$commits = @(& git log "-n$Count" '--format=%H%x09%s')
if ($LASTEXITCODE -ne 0 -or $commits.Count -eq 0) {
    throw 'Unable to read recent commits.'
}

Write-Host 'Recent commits:'
for ($index = 0; $index -lt $commits.Count; $index++) {
    Write-Host ('[{0}] {1}' -f ($index + 1), $commits[$index])
}
$selection = Read-Host "Select a promotion commit to revert (1-$($commits.Count), or Q to quit)"
if ($selection -match '^[Qq]$') {
    Write-Host 'Rollback cancelled.'
    return
}
if ($selection -notmatch '^\d+$' -or
    [int]$selection -lt 1 -or [int]$selection -gt $commits.Count) {
    throw 'Invalid commit selection.'
}

$selected = $commits[[int]$selection - 1] -split "`t", 2
$commit = $selected[0]
$subject = $selected[1]
if ($subject -match '^Merge ') {
    throw 'Merge commits are not supported by this helper; revert the promotion commit instead.'
}
$parents = (& git show -s --format=%P $commit).Trim() -split '\s+'
if ($LASTEXITCODE -ne 0 -or $parents.Count -lt 1 -or [string]::IsNullOrWhiteSpace($parents[0])) {
    throw 'The selected commit has no parent and cannot be reverted by this helper.'
}
$changedPaths = @(& git diff-tree --no-commit-id --name-only -r $commit)
if ($LASTEXITCODE -ne 0) {
    throw "Unable to inspect commit $commit."
}
if (-not ($changedPaths -match '^argocd/applicationset\.yaml$|^environments/(dev|sit|e2e|prod)/values\.yaml$')) {
    throw 'The selected commit does not change the OpenCost promotion configuration.'
}

$confirmation = Read-Host "Create a revert commit for '$subject' on main? (y/N)"
if ($confirmation -notmatch '^[Yy]$') {
    Write-Host 'Rollback cancelled.'
    return
}

$branchName = 'rollback/{0}-{1}' -f $commit.Substring(0, 7),
    (Get-Date -Format 'yyyyMMdd-HHmmss')
& git switch -c $branchName
if ($LASTEXITCODE -ne 0) {
    throw "Unable to create branch $branchName."
}
& git revert --no-edit $commit
if ($LASTEXITCODE -ne 0) {
    throw "git revert failed for $commit. Resolve the reported conflict before continuing."
}
Write-Host "Created a revert commit for $commit on branch $branchName."
