# =============================================================================
# Nettoyage : supprime tout le deploiement TaskBoard du cluster, DONNEES
# COMPRISES (la suppression du namespace supprime aussi le PVC db-data-db-0).
#
#   .\scripts\cleanup.ps1          demande confirmation
#   .\scripts\cleanup.ps1 -Yes     sans confirmation
# =============================================================================
param(
    [switch]$Yes
)
$Ns = "taskboard"

if (-not $Yes) {
    $answer = Read-Host "Supprimer le namespace $Ns et TOUTES ses donnees ? [o/N]"
    if ($answer -notmatch "^(o|oui|y|yes)$") { Write-Host "Annule."; exit 0 }
}

kubectl delete namespace $Ns --ignore-not-found --wait=true
Write-Host "Namespace $Ns supprime."
Write-Host ""
Write-Host "Pour aller plus loin :"
Write-Host "  - images locales   : docker image rm taskboard-web:1.0.0 taskboard-web:1.1.0"
Write-Host "  - Docker Compose   : docker compose down -v"
Write-Host "  - cluster minikube : minikube delete"
