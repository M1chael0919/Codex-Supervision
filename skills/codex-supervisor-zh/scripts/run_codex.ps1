param(
    [Parameter(Mandatory = $true)]
    [string]$PromptFile,

    [Parameter(Mandatory = $true)]
    [string]$OutputFile,

    [string]$WorkDir = (Get-Location).Path,

    [ValidateSet("read-only", "workspace-write")]
    [string]$Sandbox = "read-only",

    [string]$SessionId = "",

    [string]$SessionFile = "",

    [string]$Model = "",

    # Option 2: Micro-Step Diff Gate & Budget
    [string]$DiffOutFile = "",

    [int]$MaxFiles = 0,

    # Lightweight Deadlock / Stall Circuit Breaker
    [int]$TimeoutSeconds = 300,

    [int]$MaxConsecutiveFailures = 3
)

$ErrorActionPreference = "Stop"

# Ensure UTF-8 I/O on Windows PowerShell 5.1 (prevents Chinese mojibake)
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::InputEncoding = $utf8NoBom
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

# Ensure Node.js and npm global bin are on PATH
$extraPaths = @("$env:APPDATA\npm", "C:\Program Files\nodejs")
foreach ($p in $extraPaths) {
    if ((Test-Path -LiteralPath $p) -and ($env:Path -notlike "*$p*")) {
        $env:Path = "$p;$env:Path"
    }
}

function Resolve-AbsPath([string]$PathValue) {
    if (-not $PathValue) { return "" }
    if ([System.IO.Path]::IsPathRooted($PathValue)) {
        return [System.IO.Path]::GetFullPath($PathValue)
    }
    return [System.IO.Path]::GetFullPath((Join-Path (Get-Location).Path $PathValue))
}

function Quote-Arg([string]$Arg) {
    if ($null -eq $Arg) { return '""' }
    if ($Arg -eq "" -or $Arg -match '[\s"]') {
        $escaped = $Arg -replace '(\\*)"', '$1$1\"'
        $escaped = $escaped -replace '(\\+)$', '$1$1'
        return '"' + $escaped + '"'
    }
    return $Arg
}

function Get-FileSignatureMap([string]$RootDir, [bool]$IsGitRepo) {
    $map = @{}
    if ($IsGitRepo) {
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        try {
            $statusLines = & git -C $RootDir status --porcelain -uall 2>$null
        } finally {
            $ErrorActionPreference = $prevEap
        }
        foreach ($line in $statusLines) {
            if (-not $line -or $line.Length -lt 4) { continue }
            $code = $line.Substring(0, 2)
            $rel = $line.Substring(3).Trim().Trim('"')
            if ($rel -match ' -> ') { $rel = ($rel -split ' -> ')[-1].Trim().Trim('"') }
            if ($rel -like ".codex-review/*" -or $rel -like ".codex-review\*") { continue }
            $full = Join-Path $RootDir $rel
            if (Test-Path -LiteralPath $full -PathType Leaf) {
                $fi = Get-Item -LiteralPath $full
                $map[$rel] = "$code|$($fi.Length)|$($fi.LastWriteTimeUtc.Ticks)"
            } else {
                $map[$rel] = "$code|DELETED"
            }
        }
    } else {
        $items = Get-ChildItem -LiteralPath $RootDir -Recurse -File -ErrorAction SilentlyContinue | Where-Object {
            $_.FullName -notmatch '(\\|/)(\.git|\.codex-review|node_modules)(\\|/)'
        }
        foreach ($fi in $items) {
            $rel = $fi.FullName.Substring($RootDir.Length).TrimStart('\', '/')
            $map[$rel] = "FILE|$($fi.Length)|$($fi.LastWriteTimeUtc.Ticks)"
        }
    }
    return $map
}

function Get-DeltaFiles([hashtable]$Before, [hashtable]$After) {
    $changed = New-Object System.Collections.Generic.List[string]
    $allKeys = New-Object System.Collections.Generic.HashSet[string]
    foreach ($k in $Before.Keys) { [void]$allKeys.Add($k) }
    foreach ($k in $After.Keys) { [void]$allKeys.Add($k) }
    foreach ($k in ($allKeys | Sort-Object)) {
        $b = if ($Before.ContainsKey($k)) { $Before[$k] } else { $null }
        $a = if ($After.ContainsKey($k)) { $After[$k] } else { $null }
        if ($b -ne $a) {
            [void]$changed.Add($k)
        }
    }
    return $changed
}

function Write-DiffReport(
    [string]$ReportPath,
    [string]$RootDir,
    [bool]$IsGitRepo,
    [System.Collections.Generic.List[string]]$DeltaFiles,
    [int]$BudgetMaxFiles
) {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("# Micro-Step Workspace Diff Report")
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("- **WorkDir**: ``$RootDir``")
    [void]$sb.AppendLine("- **Changed Files In This Step**: $($DeltaFiles.Count)")
    if ($BudgetMaxFiles -gt 0) {
        $over = $DeltaFiles.Count -gt $BudgetMaxFiles
        [void]$sb.AppendLine("- **MaxFiles Budget**: $BudgetMaxFiles (Over Budget: **$over**)")
    }
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("## Changed Files List")
    if ($DeltaFiles.Count -eq 0) {
        [void]$sb.AppendLine("_No workspace file changes detected in this step._")
    } else {
        foreach ($f in $DeltaFiles) {
            [void]$sb.AppendLine("- ``$f``")
        }
    }
    [void]$sb.AppendLine("")

    if ($IsGitRepo) {
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        try {
            $diffStat = (& git -C $RootDir diff --stat 2>$null) -join "`n"
            $diffFullLines = & git -C $RootDir diff 2>$null
            $untracked = & git -C $RootDir ls-files --others --exclude-standard 2>$null
        } finally {
            $ErrorActionPreference = $prevEap
        }

        [void]$sb.AppendLine("## Git Diff Stat (Tracked Files)")
        [void]$sb.AppendLine('```text')
        if ($diffStat) { [void]$sb.AppendLine($diffStat) } else { [void]$sb.AppendLine("(no tracked diff)") }
        [void]$sb.AppendLine('```')
        [void]$sb.AppendLine("")

        if ($diffFullLines -and $diffFullLines.Count -gt 0) {
            [void]$sb.AppendLine("## Git Diff Patch (Tracked Files)")
            [void]$sb.AppendLine('```diff')
            $maxLines = 800
            if ($diffFullLines.Count -gt $maxLines) {
                [void]$sb.AppendLine(($diffFullLines | Select-Object -First $maxLines) -join "`n")
                [void]$sb.AppendLine("... [TRUNCATED: $($diffFullLines.Count - $maxLines) more lines] ...")
            } else {
                [void]$sb.AppendLine($diffFullLines -join "`n")
            }
            [void]$sb.AppendLine('```')
            [void]$sb.AppendLine("")
        }

        $stepUntracked = @($untracked | Where-Object { $_ -and $DeltaFiles.Contains($_) })
        if ($stepUntracked.Count -gt 0) {
            [void]$sb.AppendLine("## New Untracked Files Created In This Step")
            foreach ($uf in $stepUntracked) {
                $full = Join-Path $RootDir $uf
                if (Test-Path -LiteralPath $full -PathType Leaf) {
                    $lines = Get-Content -LiteralPath $full -Encoding UTF8 -ErrorAction SilentlyContinue
                    $lineCount = if ($lines) { $lines.Count } else { 0 }
                    [void]$sb.AppendLine("### ``$uf`` ($lineCount lines)")
                    [void]$sb.AppendLine('```')
                    if ($lineCount -gt 200) {
                        [void]$sb.AppendLine(($lines | Select-Object -First 200) -join "`n")
                        [void]$sb.AppendLine("... [TRUNCATED: $($lineCount - 200) more lines] ...")
                    } elseif ($lines) {
                        [void]$sb.AppendLine($lines -join "`n")
                    }
                    [void]$sb.AppendLine('```')
                    [void]$sb.AppendLine("")
                }
            }
        }
    } else {
        if ($DeltaFiles.Count -gt 0) {
            [void]$sb.AppendLine("## Changed File Previews (Non-Git Directory)")
            foreach ($df in $DeltaFiles) {
                $full = Join-Path $RootDir $df
                if (Test-Path -LiteralPath $full -PathType Leaf) {
                    $lines = Get-Content -LiteralPath $full -Encoding UTF8 -ErrorAction SilentlyContinue
                    $lineCount = if ($lines) { $lines.Count } else { 0 }
                    [void]$sb.AppendLine("### ``$df`` ($lineCount lines)")
                    [void]$sb.AppendLine('```')
                    if ($lineCount -gt 200) {
                        [void]$sb.AppendLine(($lines | Select-Object -First 200) -join "`n")
                        [void]$sb.AppendLine("... [TRUNCATED: $($lineCount - 200) more lines] ...")
                    } elseif ($lines) {
                        [void]$sb.AppendLine($lines -join "`n")
                    }
                    [void]$sb.AppendLine('```')
                    [void]$sb.AppendLine("")
                }
            }
        }
    }

    $repDir = Split-Path -Parent $ReportPath
    if ($repDir -and -not (Test-Path -LiteralPath $repDir)) {
        New-Item -ItemType Directory -Path $repDir -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($ReportPath, $sb.ToString(), $utf8NoBom)
}

# Locate codex binary/entry point (prefer direct node.exe + codex.js for clean process control)
$exePath = $null
$baseArgs = @()
$npmCodexJs = Join-Path $env:APPDATA "npm\node_modules\@openai\codex\bin\codex.js"
$nodeCmd = Get-Command node.exe -ErrorAction SilentlyContinue
if (-not $nodeCmd -and (Test-Path -LiteralPath "C:\Program Files\nodejs\node.exe")) {
    $nodeCmd = @{ Source = "C:\Program Files\nodejs\node.exe" }
}
if ($nodeCmd -and (Test-Path -LiteralPath $npmCodexJs)) {
    $exePath = $nodeCmd.Source
    $baseArgs = @($npmCodexJs)
} else {
    $cmd = Get-Command codex.exe -ErrorAction SilentlyContinue
    if (-not $cmd) { $cmd = Get-Command codex.cmd -ErrorAction SilentlyContinue }
    if (-not $cmd) { $cmd = Get-Command codex -ErrorAction SilentlyContinue }
    if ($cmd -and $cmd.Source) {
        $exePath = $cmd.Source
    }
}
if (-not $exePath) {
    Write-Error "codex CLI not found. Install via: npm install -g @openai/codex"
    exit 1
}

if (-not (Test-Path -LiteralPath $PromptFile)) {
    Write-Error "PromptFile not found: $PromptFile"
    exit 1
}

$resolvedWorkDir = (Resolve-Path -LiteralPath $WorkDir).Path
$resolvedPromptFile = (Resolve-Path -LiteralPath $PromptFile).Path
$resolvedOutputFile = Resolve-AbsPath $OutputFile
$resolvedSessionFile = Resolve-AbsPath $SessionFile
$resolvedDiffOutFile = Resolve-AbsPath $DiffOutFile

foreach ($targetFile in @($resolvedOutputFile, $resolvedSessionFile, $resolvedDiffOutFile)) {
    if ($targetFile) {
        $d = Split-Path -Parent $targetFile
        if ($d -and -not (Test-Path -LiteralPath $d)) {
            New-Item -ItemType Directory -Path $d -Force | Out-Null
        }
    }
}

# Detect git repo and snapshot workspace state before running Codex
$isGitRepo = $false
$gitCmd = Get-Command git -ErrorAction SilentlyContinue
if ($gitCmd) {
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $inside = & git -C $resolvedWorkDir rev-parse --is-inside-work-tree 2>$null
        if ($LASTEXITCODE -eq 0 -and "$inside".Trim() -eq "true") {
            $isGitRepo = $true
        }
    } finally {
        $ErrorActionPreference = $prevEap
    }
}

$shouldTrackDiff = [bool]($resolvedDiffOutFile -or $Sandbox -eq "workspace-write" -or $MaxFiles -gt 0)
$beforeMap = if ($shouldTrackDiff) { Get-FileSignatureMap -RootDir $resolvedWorkDir -IsGitRepo $isGitRepo } else { @{} }

$promptText = [System.IO.File]::ReadAllText($resolvedPromptFile, $utf8NoBom)

# Build codex exec arguments
$argsList = @()
$argsList += $baseArgs
$argsList += "exec"

if ($SessionId) {
    $argsList += "resume"
    $argsList += $SessionId
    $argsList += "--skip-git-repo-check"
    $argsList += "--json"
    $argsList += "-o"
    $argsList += $resolvedOutputFile
    if ($Model) {
        $argsList += "-m"
        $argsList += $Model
    }
    $argsList += "-"
} else {
    $argsList += "-C"
    $argsList += $resolvedWorkDir
    $argsList += "-s"
    $argsList += $Sandbox
    $argsList += "--skip-git-repo-check"
    $argsList += "--json"
    $argsList += "-o"
    $argsList += $resolvedOutputFile
    if ($Model) {
        $argsList += "-m"
        $argsList += $Model
    }
    $argsList += "-"
}

$logFile = "$resolvedOutputFile.events.jsonl"
$detectedThreadId = $SessionId
$abortReason = "NONE"
$consecutiveFailures = 0
$totalCommandFailures = 0
$allLines = New-Object System.Collections.Generic.List[string]

$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $exePath
$psi.Arguments = (($argsList | ForEach-Object { Quote-Arg $_ }) -join " ")
$psi.WorkingDirectory = $resolvedWorkDir
$psi.UseShellExecute = $false
$psi.CreateNoWindow = $true
$psi.RedirectStandardInput = $true
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$psi.StandardOutputEncoding = $utf8NoBom
$psi.StandardErrorEncoding = $utf8NoBom

$proc = New-Object System.Diagnostics.Process
$proc.StartInfo = $psi

$sw = [System.Diagnostics.Stopwatch]::StartNew()
[void]$proc.Start()

# Write UTF-8 prompt to stdin and close
$stdinWriter = New-Object System.IO.StreamWriter($proc.StandardInput.BaseStream, $utf8NoBom)
$stdinWriter.Write($promptText)
$stdinWriter.Flush()
$stdinWriter.Close()

function Process-StdoutLine([string]$line) {
    [void]$allLines.Add($line)
    $s = $line.Trim()
    if (-not ($s.StartsWith("{") -and $s.EndsWith("}"))) { return }
    try {
        $obj = $s | ConvertFrom-Json
        if (-not $script:detectedThreadId) {
            if ($obj.thread_id) { $script:detectedThreadId = [string]$obj.thread_id }
            elseif ($obj.session_id) { $script:detectedThreadId = [string]$obj.session_id }
        }
        # Track consecutive failed command executions for lightweight deadlock breaker
        if ($obj.type -eq "item.completed" -and $null -ne $obj.item) {
            $item = $obj.item
            if ($item.PSObject.Properties.Match("exit_code").Count -gt 0 -and $null -ne $item.exit_code) {
                $code = [int]$item.exit_code
                if ($code -ne 0) {
                    $script:consecutiveFailures++
                    $script:totalCommandFailures++
                } else {
                    $script:consecutiveFailures = 0
                }
            }
        }
    } catch {
        # Ignore non-JSON lines
    }
}

function Kill-ProcessTree([int]$ProcessId) {
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & taskkill /T /F /PID $ProcessId 2>$null | Out-Null
    } finally {
        $ErrorActionPreference = $prevEap
    }
}

# PS 5.1-safe async line streaming (no cross-thread scriptblock callbacks)
$outTask = $proc.StandardOutput.ReadLineAsync()
$errTask = $proc.StandardError.ReadLineAsync()

while ($true) {
    while ($null -ne $outTask -and $outTask.IsCompleted) {
        $line = $outTask.GetAwaiter().GetResult()
        if ($null -eq $line) {
            $outTask = $null
        } else {
            Process-StdoutLine $line
            $outTask = $proc.StandardOutput.ReadLineAsync()
        }
    }
    while ($null -ne $errTask -and $errTask.IsCompleted) {
        $errLine = $errTask.GetAwaiter().GetResult()
        if ($null -eq $errLine) {
            $errTask = $null
        } else {
            [void]$allLines.Add("[stderr] $errLine")
            $errTask = $proc.StandardError.ReadLineAsync()
        }
    }

    if ($MaxConsecutiveFailures -gt 0 -and $consecutiveFailures -ge $MaxConsecutiveFailures) {
        $abortReason = "CONSECUTIVE_FAILURES"
        Kill-ProcessTree $proc.Id
        break
    }
    if ($TimeoutSeconds -gt 0 -and $sw.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
        $abortReason = "TIMEOUT"
        Kill-ProcessTree $proc.Id
        break
    }
    if ($proc.HasExited -and $null -eq $outTask -and $null -eq $errTask) {
        break
    }
    Start-Sleep -Milliseconds 100
}

try { $proc.WaitForExit(3000) | Out-Null } catch {}

# Best-effort drain after exit/kill
if ($null -ne $outTask -and $outTask.IsCompleted -and -not $outTask.IsFaulted -and -not $outTask.IsCanceled) {
    $line = $outTask.GetAwaiter().GetResult()
    if ($null -ne $line) { Process-StdoutLine $line }
}
if ($null -ne $errTask -and $errTask.IsCompleted -and -not $errTask.IsFaulted -and -not $errTask.IsCanceled) {
    $errLine = $errTask.GetAwaiter().GetResult()
    if ($null -ne $errLine) { [void]$allLines.Add("[stderr] $errLine") }
}

$sw.Stop()
$exitCode = if ($abortReason -eq "TIMEOUT") { 124 }
elseif ($abortReason -eq "CONSECUTIVE_FAILURES") { 125 }
else { $proc.ExitCode }

[System.IO.File]::WriteAllLines($logFile, $allLines, $utf8NoBom)

if ($resolvedSessionFile -and $detectedThreadId) {
    [System.IO.File]::WriteAllText($resolvedSessionFile, $detectedThreadId, $utf8NoBom)
}

# Capture post-run diff snapshot (even if aborted!)
$deltaFiles = New-Object System.Collections.Generic.List[string]
$overFileBudget = $false
if ($shouldTrackDiff) {
    $afterMap = Get-FileSignatureMap -RootDir $resolvedWorkDir -IsGitRepo $isGitRepo
    $deltaFiles = Get-DeltaFiles -Before $beforeMap -After $afterMap
    if ($MaxFiles -gt 0 -and $deltaFiles.Count -gt $MaxFiles) {
        $overFileBudget = $true
    }
    if ($resolvedDiffOutFile) {
        Write-DiffReport -ReportPath $resolvedDiffOutFile -RootDir $resolvedWorkDir -IsGitRepo $isGitRepo -DeltaFiles $deltaFiles -BudgetMaxFiles $MaxFiles
    }
}

Write-Output "CODEX_EXIT_CODE=$exitCode"
Write-Output "CODEX_ABORT_REASON=$abortReason"
Write-Output "CODEX_ELAPSED_SEC=$([Math]::Round($sw.Elapsed.TotalSeconds, 1))"
Write-Output "CODEX_THREAD_ID=$detectedThreadId"
Write-Output "CODEX_CONSECUTIVE_FAILURES=$consecutiveFailures"
Write-Output "CODEX_TOTAL_CMD_FAILURES=$totalCommandFailures"
Write-Output "CODEX_CHANGED_FILES_COUNT=$($deltaFiles.Count)"
Write-Output "CODEX_OVER_FILE_BUDGET=$overFileBudget"
Write-Output "CODEX_OUTPUT_FILE=$resolvedOutputFile"
if ($resolvedDiffOutFile) {
    Write-Output "CODEX_DIFF_FILE=$resolvedDiffOutFile"
}
Write-Output "CODEX_LOG_FILE=$logFile"

if ($exitCode -ne 0) {
    Write-Output "CODEX_ERROR_TAIL:"
    $allLines | Select-Object -Last 15 | ForEach-Object { Write-Output "$_" }
    exit $exitCode
}
