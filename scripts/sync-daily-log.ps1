$ErrorActionPreference = "Stop"

$repoPath = "C:\Users\KIIT0001\daily-dev-log"
Set-Location $repoPath

git pull --rebase origin main

$today = Get-Date -Format "yyyy-MM-dd"
$now = Get-Date -Format "HH:mm:ss"
$logDir = Join-Path $repoPath "logs"
if (-not (Test-Path $logDir)) {
    New-Item -ItemType Directory -Path $logDir | Out-Null
}

$logFile = Join-Path $logDir "$today.md"
if (-not (Test-Path $logFile)) {
    Set-Content -Path $logFile -Value "# Daily Dev Log — $today`r`n" -Encoding UTF8
}

for ($i = 1; $i -le 10; $i++) {
    Add-Content -Path $logFile -Value "- Local sync check-in #$i at $now IST" -Encoding UTF8
    git add logs/
    git commit -m "chore(log): $today local daily sync #$i"
}
git push origin main
