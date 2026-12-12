# =============================================================================
# Analyse de vulnerabilites des images (bonus DOC-7) avec Trivy, dans un conteneur.
# Equivalent PowerShell de scan-image.sh. Rapports ecrits dans docs\securite\.
#
# Usage :  .\scripts\scan-image.ps1 [-Version 1.0.0]
# =============================================================================
param(
    [string]$Version = "1.0.0"
)
$ErrorActionPreference = "Stop"
Set-Location (Join-Path $PSScriptRoot "..")

$TrivyImage = "aquasec/trivy:0.77.0"
$OutDir = "docs/securite"
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

function Invoke-Scan([string]$Image, [string]$Output) {
    Write-Host "==> Analyse de $Image -> $Output"
    docker run --rm `
        -v /var/run/docker.sock:/var/run/docker.sock `
        -v trivy-cache:/root/.cache/ `
        $TrivyImage image --scanners vuln,secret --severity HIGH,CRITICAL --no-progress $Image |
        Tee-Object -FilePath $Output
}

Invoke-Scan "taskboard-web:$Version" "$OutDir/trivy-taskboard-web-$Version.txt"
Invoke-Scan "postgres:16.16-alpine" "$OutDir/trivy-postgres-16.16-alpine.txt"

Write-Host ""
Write-Host "Rapports ecrits dans $OutDir : commentez-les dans le rapport (section securite)."
