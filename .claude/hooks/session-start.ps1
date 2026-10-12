# SessionStart hook.
# 1. In a git worktree, link .trekker to the main checkout's .trekker (directory junction)
#    so every session shares one Trekker DB.
# 2. Print session reminders (added to Claude's context).

$ErrorActionPreference = 'SilentlyContinue'

$top = (git rev-parse --show-toplevel 2>$null)
$common = (git rev-parse --path-format=absolute --git-common-dir 2>$null)

if ($top -and $common) {
    $top = (Resolve-Path $top).Path
    $main = (Resolve-Path (Split-Path $common -Parent)).Path
    if ($top -ne $main) {
        $link = Join-Path $top '.trekker'
        $target = Join-Path $main '.trekker'
        if (-not (Test-Path $link) -and (Test-Path $target)) {
            New-Item -ItemType Junction -Path $link -Target $target | Out-Null
            Write-Output "Trekker: linked worktree .trekker -> $target"
        }
    }
}

Write-Output 'Session rules: invoke the caveman skill (full) for chat. Follow docs/WORKFLOW.md: one Trekker task per session; use task-start / task-finish skills.'
