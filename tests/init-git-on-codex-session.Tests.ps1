param(
    [Parameter(Mandatory = $true)]
    [string]$ScriptPath
)

$ErrorActionPreference = 'Stop'
$allowedRoot = [IO.Path]::GetFullPath('C:\Users\Admin\Documents\Codex').TrimEnd([char[]]@('\','/'))
$testRoot = Join-Path $allowedRoot ('_codex_git_hook_test_' + [guid]::NewGuid().ToString('N'))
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
    $allowedBoundary = $allowedRoot + [IO.Path]::DirectorySeparatorChar
    Assert-True ($resolvedTestRoot.StartsWith($allowedBoundary, [StringComparison]::OrdinalIgnoreCase)) 'Unsafe test cleanup path'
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
        $allowedBoundary = $allowedRoot + [IO.Path]::DirectorySeparatorChar
        if ($resolvedTestRoot.StartsWith($allowedBoundary, [StringComparison]::OrdinalIgnoreCase)) {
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
