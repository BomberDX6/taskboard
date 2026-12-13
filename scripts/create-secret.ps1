# =============================================================================
# Cree le Secret "db-credentials" (exigence SEC-1). Equivalent PowerShell
# de create-secret.sh. Le mot de passe n'est jamais ecrit dans un fichier.
#
#   .\scripts\create-secret.ps1            mot de passe aleatoire (32 caracteres)
#   .\scripts\create-secret.ps1 -Prompt    saisie masquee du mot de passe
#   .\scripts\create-secret.ps1 -Force     remplace un Secret existant
#
# Idempotent : si le Secret existe deja, le script ne change rien.
# =============================================================================
param(
    [switch]$Prompt,
    [switch]$Force
)
Set-Location (Join-Path $PSScriptRoot "..")

$Ns = "taskboard"
$Name = "db-credentials"

kubectl get namespace $Ns 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) {
    kubectl apply -f k8s/00-namespace.yaml
    if ($LASTEXITCODE -ne 0) { throw "Creation du namespace impossible (cluster demarre ?)" }
}

kubectl get secret $Name -n $Ns 2>$null | Out-Null
if ($LASTEXITCODE -eq 0) {
    if (-not $Force) {
        Write-Host "Le Secret $Name existe deja dans $Ns : rien a faire (-Force pour le remplacer)."
        exit 0
    }
    Write-Host "ATTENTION : une base deja initialisee garde son ANCIEN mot de passe."
    Write-Host "            Apres remplacement, repartez d'une base vide :"
    Write-Host "            kubectl delete statefulset db -n $Ns ; kubectl delete pvc db-data-db-0 -n $Ns"
    Write-Host "            puis kubectl apply -f k8s/"
    kubectl delete secret $Name -n $Ns
}

if ($Prompt) {
    $s1 = Read-Host "Mot de passe de la base (12 caracteres minimum)" -AsSecureString
    $s2 = Read-Host "Confirmation" -AsSecureString
    $Password = [System.Net.NetworkCredential]::new("", $s1).Password
    $Confirm = [System.Net.NetworkCredential]::new("", $s2).Password
    if ($Password -ne $Confirm) { throw "Les deux saisies different." }
    if ($Password.Length -lt 12) { throw "Mot de passe trop court." }
} else {
    $chars = [char[]]"ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789"
    $bytes = New-Object byte[] 32
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($bytes)
    $Password = -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
}

kubectl create secret generic $Name -n $Ns "--from-literal=DB_PASSWORD=$Password"
if ($LASTEXITCODE -ne 0) { throw "Creation du Secret impossible" }
kubectl label secret $Name -n $Ns app=taskboard | Out-Null
Remove-Variable Password, Confirm -ErrorAction SilentlyContinue

Write-Host "Secret $Name cree dans le namespace $Ns (mot de passe non affiche)."
Write-Host "Pour le lire si besoin :"
Write-Host "  [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((kubectl get secret $Name -n $Ns -o jsonpath='{.data.DB_PASSWORD}')))"
