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

    $gitCommand = Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $gitCommand) {
        $gitCommand = Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    }
    if (-not $gitCommand) {
        Write-HookWarning 'Git is not available on PATH.'
        exit 0
    }

    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        & $gitCommand.Path -C $cwdFull rev-parse --is-inside-work-tree >$null 2>$null
        $repositoryProbeExitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    if ($repositoryProbeExitCode -eq 0) {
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
