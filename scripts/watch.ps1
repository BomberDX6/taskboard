# =============================================================================
# Interroge l'application en boucle et affiche quel Pod repond, avec quelle
# version (equivalent PowerShell de watch.sh). Demonstrations : repartition
# de charge (APP-6), suppression d'un Pod web (T5), rolling update (T9).
#
# Usage : .\scripts\watch.ps1 -Url <URL>
#   URL : celle affichee par "minikube service web -n taskboard --url"
#         ou http://taskboard.local avec l'Ingress
# Ctrl+C arrete la boucle et affiche le bilan.
# =============================================================================
param(
    [Parameter(Mandatory = $true)]
    [string]$Url
)
$Url = $Url.TrimEnd("/")
$ok = 0
$ko = 0

Write-Host "Requetes vers $Url/api/info toutes les 0,5 s (Ctrl+C pour arreter)"
try {
    while ($true) {
        $now = Get-Date -Format "HH:mm:ss"
        try {
            # -DisableKeepAlive : nouvelle connexion a chaque appel (le Service peut changer de Pod)
            $info = Invoke-RestMethod -Uri "$Url/api/info" -TimeoutSec 2 -DisableKeepAlive
            $ok++
            Write-Host ("{0}  200  pod={1,-34} version={2}" -f $now, $info.pod, $info.version)
        } catch {
            $ko++
            Write-Host ("{0}  ECHEC  {1}" -f $now, $_.Exception.Message) -ForegroundColor Red
        }
        Start-Sleep -Milliseconds 500
    }
} finally {
    Write-Host ""
    Write-Host "Bilan : $ok requetes reussies, $ko en echec"
}
