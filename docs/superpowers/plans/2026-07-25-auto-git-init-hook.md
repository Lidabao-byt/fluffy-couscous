# Automatic Git Initialization Hook Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Install a user-level Codex `SessionStart` hook that runs `git init` only for non-repository task directories under `C:\Users\Admin\Documents\Codex`.

**Architecture:** A versioned PowerShell hook reads Codex hook JSON from standard input, validates `cwd` against the allowed root, skips existing repositories, and initializes only eligible directories. A versioned `hooks.json` template registers the script for every `SessionStart` source; the tested files are then copied to the user-level Codex configuration directory.

**Tech Stack:** Windows PowerShell 5.1, Git CLI, Codex user-level lifecycle hooks, JSON.

## Global Constraints

- Allowed root is exactly `C:\Users\Admin\Documents\Codex`.
- Paths outside the allowed root must be skipped.
- Existing repositories and their subdirectories must not receive nested `.git` directories.
- The hook may run `git init` only; it must not stage, commit, configure identity, create remotes, delete files, or alter existing history.
- Invalid input, missing Git, and initialization failures must warn without blocking the Codex task.
- Existing user hooks must never be overwritten without inspection and an explicit merge.

---

## File Structure

- `tools/init-git-on-codex-session.ps1`: versioned hook implementation.
- `tests/init-git-on-codex-session.Tests.ps1`: isolated behavioral test harness.
- `config/codex/auto-git-init-hooks.json`: versioned user-hook configuration template.
- `C:\Users\Admin\.codex\hooks\init-git.ps1`: installed copy of the tested hook.
- `C:\Users\Admin\.codex\hooks.json`: installed user-level Codex hook registration.

### Task 1: Implement and test the scoped Git initialization script

**Files:**

- Create: `tests/init-git-on-codex-session.Tests.ps1`
- Create: `tools/init-git-on-codex-session.ps1`

**Interfaces:**

- Consumes: JSON on standard input containing a string `cwd` field.
- Produces: exit code `0`; no output when skipped; a short informational line after initialization; a short warning for invalid input or Git failures.
- Side effect: creates `<cwd>\.git` only when `cwd` is inside the allowed root and is not already inside a Git repository.

- [ ] **Step 1: Write the failing behavioral test**

Create `tests/init-git-on-codex-session.Tests.ps1` with:

```powershell
param(
    [Parameter(Mandatory = $true)]
    [string]$ScriptPath
)

$ErrorActionPreference = 'Stop'
$workspaceRoot = [IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot))
$testRoot = Join-Path $workspaceRoot 'work\git-hook-tests'
$outsideRoot = Join-Path ([IO.Path]::GetTempPath()) ('codex-git-hook-outside-' + [guid]::NewGuid().ToString('N'))
$passed = 0

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        throw $Message
    }
}

function Invoke-Hook {
    param([string]$WorkingDirectory)
    $payload = @{
        session_id = 'test-session'
        cwd = $WorkingDirectory
        hook_event_name = 'SessionStart'
        source = 'startup'
    } | ConvertTo-Json -Compress

    $output = $payload | & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ScriptPath 2>&1
    Assert-True ($LASTEXITCODE -eq 0) "Hook returned exit code $LASTEXITCODE for $WorkingDirectory"
    return ($output -join "`n")
}

function Run-Test {
    param([string]$Name, [scriptblock]$Body)
    & $Body
    $script:passed++
    Write-Output "PASS $Name"
}

if (-not (Test-Path -LiteralPath $ScriptPath -PathType Leaf)) {
    throw "Hook script not found: $ScriptPath"
}

if (Test-Path -LiteralPath $testRoot) {
    $resolvedTestRoot = [IO.Path]::GetFullPath($testRoot)
    Assert-True ($resolvedTestRoot.StartsWith($workspaceRoot, [StringComparison]::OrdinalIgnoreCase)) 'Unsafe test cleanup path'
    Remove-Item -LiteralPath $testRoot -Recurse -Force
}

New-Item -ItemType Directory -Path $testRoot -Force | Out-Null
New-Item -ItemType Directory -Path $outsideRoot -Force | Out-Null

try {
    $plain = Join-Path $testRoot 'plain'
    $parentRepo = Join-Path $testRoot 'parent-repo'
    $child = Join-Path $parentRepo 'child'
    New-Item -ItemType Directory -Path $plain,$child -Force | Out-Null

    Run-Test 'initializes an eligible non-repository directory' {
        $message = Invoke-Hook -WorkingDirectory $plain
        Assert-True (Test-Path -LiteralPath (Join-Path $plain '.git') -PathType Container) 'Eligible directory was not initialized'
        Assert-True ($message -match 'Initialized Git repository') 'Initialization message was not emitted'
    }

    Run-Test 'is idempotent for an existing repository' {
        $marker = Join-Path $plain '.git\codex-marker'
        New-Item -ItemType File -Path $marker -Force | Out-Null
        $message = Invoke-Hook -WorkingDirectory $plain
        Assert-True (Test-Path -LiteralPath $marker -PathType Leaf) 'Existing repository metadata changed'
        Assert-True ([string]::IsNullOrWhiteSpace($message)) 'Existing repository should be skipped silently'
    }

    Run-Test 'does not create a nested repository in a repository child' {
        & git -C $parentRepo init | Out-Null
        Assert-True ($LASTEXITCODE -eq 0) 'Test parent repository could not be initialized'
        $message = Invoke-Hook -WorkingDirectory $child
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $child '.git'))) 'Nested repository was created'
        Assert-True ([string]::IsNullOrWhiteSpace($message)) 'Repository child should be skipped silently'
    }

    Run-Test 'skips directories outside the allowed root' {
        $message = Invoke-Hook -WorkingDirectory $outsideRoot
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $outsideRoot '.git'))) 'Out-of-scope directory was initialized'
        Assert-True ([string]::IsNullOrWhiteSpace($message)) 'Out-of-scope directory should be skipped silently'
    }

    Run-Test 'invalid JSON warns without failing' {
        $output = '{broken-json' | & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ScriptPath 2>&1
        Assert-True ($LASTEXITCODE -eq 0) 'Invalid JSON blocked execution'
        Assert-True (($output -join "`n") -match 'Warning') 'Invalid JSON did not emit a warning'
    }

    Write-Output "RESULT $passed/5 passed"
}
finally {
    if (Test-Path -LiteralPath $testRoot) {
        $resolvedTestRoot = [IO.Path]::GetFullPath($testRoot)
        if ($resolvedTestRoot.StartsWith($workspaceRoot, [StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -LiteralPath $testRoot -Recurse -Force
        }
    }
    if (Test-Path -LiteralPath $outsideRoot) {
        $resolvedOutsideRoot = [IO.Path]::GetFullPath($outsideRoot)
        $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
        if ($resolvedOutsideRoot.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -LiteralPath $outsideRoot -Recurse -Force
        }
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

Run:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\init-git-on-codex-session.Tests.ps1 -ScriptPath .\tools\init-git-on-codex-session.ps1
```

Expected: exit code is nonzero and output contains `Hook script not found`.

- [ ] **Step 3: Implement the minimal hook**

Create `tools/init-git-on-codex-session.ps1` with:

```powershell
$ErrorActionPreference = 'Stop'
$allowedRoot = [IO.Path]::GetFullPath('C:\Users\Admin\Documents\Codex').TrimEnd([char[]]@('\','/'))

function Write-HookWarning {
    param([string]$Message)
    Write-Output "[auto-git-init] Warning: $Message"
}

try {
    $rawInput = [Console]::In.ReadToEnd()
    $payload = $rawInput | ConvertFrom-Json
    $cwd = [string]$payload.cwd

    if ([string]::IsNullOrWhiteSpace($cwd)) {
        Write-HookWarning 'SessionStart input did not contain cwd.'
        exit 0
    }

    $cwdFull = [IO.Path]::GetFullPath($cwd).TrimEnd([char[]]@('\','/'))
    $rootBoundary = $allowedRoot + [IO.Path]::DirectorySeparatorChar
    $insideAllowedRoot =
        $cwdFull.Equals($allowedRoot, [StringComparison]::OrdinalIgnoreCase) -or
        $cwdFull.StartsWith($rootBoundary, [StringComparison]::OrdinalIgnoreCase)

    if (-not $insideAllowedRoot) {
        exit 0
    }

    if (-not (Test-Path -LiteralPath $cwdFull -PathType Container)) {
        Write-HookWarning "Working directory does not exist: $cwdFull"
        exit 0
    }

    $gitCommand = Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue
    if (-not $gitCommand) {
        $gitCommand = Get-Command git -CommandType Application -ErrorAction SilentlyContinue
    }
    if (-not $gitCommand) {
        Write-HookWarning 'Git is not available on PATH.'
        exit 0
    }

    & $gitCommand.Path -C $cwdFull rev-parse --is-inside-work-tree *> $null
    if ($LASTEXITCODE -eq 0) {
        exit 0
    }

    $initOutput = & $gitCommand.Path -C $cwdFull init 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-HookWarning ("git init failed: " + (($initOutput | Out-String).Trim()))
        exit 0
    }

    Write-Output "[auto-git-init] Initialized Git repository in $cwdFull"
    exit 0
}
catch {
    Write-HookWarning $_.Exception.Message
    exit 0
}
```

- [ ] **Step 4: Run the complete behavioral test**

Run:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\init-git-on-codex-session.Tests.ps1 -ScriptPath .\tools\init-git-on-codex-session.ps1
```

Expected: exit code `0`, five `PASS` lines, and `RESULT 5/5 passed`.

- [ ] **Step 5: Commit the tested implementation**

Run:

```powershell
git add -- tools/init-git-on-codex-session.ps1 tests/init-git-on-codex-session.Tests.ps1
git commit -m "feat: add scoped Codex git initialization hook"
```

Expected: one commit containing only the hook and its behavioral test.

### Task 2: Register and install the user-level SessionStart hook

**Files:**

- Create: `config/codex/auto-git-init-hooks.json`
- Install: `C:\Users\Admin\.codex\hooks\init-git.ps1`
- Install: `C:\Users\Admin\.codex\hooks.json`

**Interfaces:**

- Consumes: the tested script from Task 1.
- Produces: a valid Codex user-level `SessionStart` registration for `startup`, `resume`, `clear`, and `compact`.
- Depends on: `C:\Users\Admin\.codex\hooks.json` remaining absent. If it appears before installation, stop and merge after inspection instead of copying over it.

- [ ] **Step 1: Create the hook configuration template**

Create `config/codex/auto-git-init-hooks.json` with:

```json
{
  "description": "Initialize Git for Codex task folders under C:\\Users\\Admin\\Documents\\Codex.",
  "hooks": {
    "SessionStart": [
      {
        "matcher": "startup|resume|clear|compact",
        "hooks": [
          {
            "type": "command",
            "command": "powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"C:\\Users\\Admin\\.codex\\hooks\\init-git.ps1\"",
            "commandWindows": "powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"C:\\Users\\Admin\\.codex\\hooks\\init-git.ps1\"",
            "timeout": 30,
            "statusMessage": "Checking Git repository"
          }
        ]
      }
    ]
  }
}
```

- [ ] **Step 2: Validate the configuration template**

Run:

```powershell
$config = Get-Content -LiteralPath '.\config\codex\auto-git-init-hooks.json' -Raw -Encoding UTF8 | ConvertFrom-Json
if ($config.hooks.SessionStart.Count -ne 1) { throw 'Expected one SessionStart matcher group' }
if ($config.hooks.SessionStart[0].hooks[0].type -ne 'command') { throw 'Expected a command hook' }
if ($config.hooks.SessionStart[0].hooks[0].commandWindows -notmatch 'init-git\.ps1') { throw 'Installed script path is missing' }
'HOOK_CONFIG_OK'
```

Expected: exit code `0` and output `HOOK_CONFIG_OK`.

- [ ] **Step 3: Re-check the user configuration targets**

Run:

```powershell
$targets = @(
    'C:\Users\Admin\.codex\hooks.json',
    'C:\Users\Admin\.codex\hooks\init-git.ps1'
)
$targets | ForEach-Object {
    if (Test-Path -LiteralPath $_) {
        throw "Target appeared after planning and must be inspected before installation: $_"
    }
}
'INSTALL_TARGETS_CLEAR'
```

Expected: exit code `0` and output `INSTALL_TARGETS_CLEAR`.

- [ ] **Step 4: Install the tested script and hook configuration**

Run with the required user approval because the targets are outside the workspace:

```powershell
New-Item -ItemType Directory -Path 'C:\Users\Admin\.codex\hooks' -Force | Out-Null
Copy-Item -LiteralPath '.\tools\init-git-on-codex-session.ps1' -Destination 'C:\Users\Admin\.codex\hooks\init-git.ps1'
Copy-Item -LiteralPath '.\config\codex\auto-git-init-hooks.json' -Destination 'C:\Users\Admin\.codex\hooks.json'
```

Expected: both user-level files exist and no pre-existing hook configuration is overwritten.

- [ ] **Step 5: Verify the installed files and behavior**

Run:

```powershell
$sourceHash = (Get-FileHash -LiteralPath '.\tools\init-git-on-codex-session.ps1' -Algorithm SHA256).Hash
$installedHash = (Get-FileHash -LiteralPath 'C:\Users\Admin\.codex\hooks\init-git.ps1' -Algorithm SHA256).Hash
if ($sourceHash -ne $installedHash) { throw 'Installed hook differs from tested source' }

$installedConfig = Get-Content -LiteralPath 'C:\Users\Admin\.codex\hooks.json' -Raw -Encoding UTF8 | ConvertFrom-Json
if ($installedConfig.hooks.SessionStart.Count -ne 1) { throw 'Installed SessionStart hook is invalid' }

powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\init-git-on-codex-session.Tests.ps1 -ScriptPath 'C:\Users\Admin\.codex\hooks\init-git.ps1'
```

Expected: matching hashes, valid JSON, five `PASS` lines, and `RESULT 5/5 passed`.

- [ ] **Step 6: Commit the configuration template**

Run:

```powershell
git add -- config/codex/auto-git-init-hooks.json
git commit -m "chore: register Codex git initialization hook"
```

Expected: a commit containing only the versioned hook configuration template.

### Task 3: Final activation handoff

**Files:**

- Verify: `C:\Users\Admin\.codex\hooks.json`
- Verify: `C:\Users\Admin\.codex\hooks\init-git.ps1`

**Interfaces:**

- Consumes: installed and tested hook files from Task 2.
- Produces: user instructions for hook trust and Codex restart.

- [ ] **Step 1: Report the exact activation requirement**

Tell the user:

```text
The hook files are installed and behavior tests passed. Open the Codex hook review with /hooks, review and trust the new SessionStart command hook, then restart Codex. The current task was initialized manually; future eligible task folders will be initialized at SessionStart after trust and restart.
```

- [ ] **Step 2: Preserve scope boundaries in the handoff**

Confirm that the installed hook:

```text
Only initializes non-repository folders under C:\Users\Admin\Documents\Codex. It does not commit, stage, configure Git identity, create remotes, or modify existing repositories.
```

