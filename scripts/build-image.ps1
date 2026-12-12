# =============================================================================
# Construit l'image taskboard-web:<VERSION> et la charge dans le cluster local
# (DOC-5). Equivalent PowerShell de build-image.sh.
#
# Usage :  .\scripts\build-image.ps1 [-Version 1.0.0]
# T9    :  .\scripts\build-image.ps1 -Version 1.1.0
# =============================================================================
param(
    [string]$Version = "1.0.0"
)
$ErrorActionPreference = "Stop"
Set-Location (Join-Path $PSScriptRoot "..")

$Image = "taskboard-web:$Version"

Write-Host "==> Construction de $Image"
docker build --build-arg "APP_VERSION=$Version" -t $Image app/
if ($LASTEXITCODE -ne 0) { throw "docker build a echoue" }

$Context = ""
try { $Context = (kubectl config current-context 2>$null) } catch { $Context = "" }
if ($Context -like "minikube*") {
    Write-Host "==> Chargement de $Image dans minikube (profil $Context)"
    minikube image load $Image -p $Context
    if ($LASTEXITCODE -ne 0) { throw "minikube image load a echoue" }
} elseif ($Context -like "kind-*") {
    $KindName = $Context.Substring(5)
    Write-Host "==> Chargement de $Image dans kind ($KindName)"
    kind load docker-image $Image --name $KindName
    if ($LASTEXITCODE -ne 0) { throw "kind load a echoue" }
} elseif ($Context -eq "docker-desktop") {
    Write-Host "==> Kubernetes de Docker Desktop : l'image locale est directement utilisable"
} else {
    Write-Host "==> Contexte kubectl '$Context' non reconnu : chargez l'image vous-meme,"
    Write-Host "    par exemple : minikube image load $Image"
}

Write-Host "Image prete : $Image"
