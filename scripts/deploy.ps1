# =============================================================================
# Deploiement complet et reproductible de TaskBoard (equivalent PowerShell
# de deploy.sh) sur le cluster du contexte kubectl courant (minikube conseille).
#
#   .\scripts\deploy.ps1               construit l'image 1.0.0 puis deploie
#   .\scripts\deploy.ps1 -SkipBuild    deploie sans reconstruire l'image
#
# Si l'execution de scripts est bloquee, lancer une fois dans ce terminal :
#   Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
# =============================================================================
param(
    [switch]$SkipBuild
)
Set-Location (Join-Path $PSScriptRoot "..")

$Ns = "taskboard"
$Version = "1.0.0"

function Step([string]$Message) { Write-Host ""; Write-Host "==> $Message" -ForegroundColor Cyan }
function Fail([string]$Message) { Write-Host "ERREUR : $Message" -ForegroundColor Red; exit 1 }

Step "1/7 Verification des outils et du cluster"
foreach ($cmd in "docker", "kubectl") {
    if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) { Fail "$cmd introuvable dans le PATH" }
}
docker info 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) { Fail "Docker ne repond pas (Docker Desktop est-il demarre ?)" }
kubectl cluster-info 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) { Fail "cluster Kubernetes injoignable (lancez d'abord : minikube start --cni=calico)" }
Write-Host "Contexte kubectl : $(kubectl config current-context)"
Write-Host "Docker           : $(docker version --format '{{.Server.Version}}')"
kubectl version 2>$null | Select-String -Pattern "Client|Server"
if (Get-Command minikube -ErrorAction SilentlyContinue) { Write-Host "minikube         : $(minikube version --short)" }

Step "2/7 Image taskboard-web:$Version"
if ($SkipBuild) {
    Write-Host "Construction ignoree (-SkipBuild)"
} else {
    & (Join-Path $PSScriptRoot "build-image.ps1") -Version $Version
    if (-not $?) { Fail "Construction de l'image impossible" }
}

Step "3/7 Namespace $Ns"
kubectl apply -f k8s/00-namespace.yaml
if ($LASTEXITCODE -ne 0) { Fail "kubectl apply du namespace a echoue" }

Step "4/7 Secret db-credentials"
& (Join-Path $PSScriptRoot "create-secret.ps1")
if (-not $?) { Fail "Creation du Secret impossible" }

Step "5/7 Certificat TLS auto-signe pour l'Ingress (bonus)"
kubectl get secret taskboard-tls -n $Ns 2>$null | Out-Null
if ($LASTEXITCODE -eq 0) {
    Write-Host "Secret taskboard-tls deja present"
} elseif (Get-Command openssl -ErrorAction SilentlyContinue) {
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("taskboard-tls-" + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $tmp | Out-Null
    try {
        openssl req -x509 -nodes -newkey rsa:2048 -days 365 -subj "/CN=taskboard.local" `
            -addext "subjectAltName=DNS:taskboard.local" `
            -keyout "$tmp/tls.key" -out "$tmp/tls.crt" 2>$null
        kubectl create secret tls taskboard-tls -n $Ns "--cert=$tmp/tls.crt" "--key=$tmp/tls.key"
        kubectl label secret taskboard-tls -n $Ns app=taskboard tier=web | Out-Null
        Write-Host "Certificat cree (la cle privee n'existe que dans le Secret)"
    } finally {
        Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    }
} else {
    Write-Host "openssl absent : HTTPS ignore (l'Ingress reste accessible en HTTP)."
    Write-Host "Astuce : Git Bash contient openssl -> bash scripts/deploy.sh --skip-build"
}

Step "6/7 kubectl apply -f k8s/"
kubectl get deployment ingress-nginx-controller -n ingress-nginx 2>$null | Out-Null
if ($LASTEXITCODE -eq 0) {
    Write-Host "Attente du controleur Ingress NGINX..."
    kubectl rollout status deployment/ingress-nginx-controller -n ingress-nginx --timeout=180s
}
kubectl apply -f k8s/
if ($LASTEXITCODE -ne 0) { Fail "kubectl apply -f k8s/ a echoue" }

Step "7/7 Attente des Pods (premier lancement : telechargement de PostgreSQL)"
kubectl rollout status statefulset/db -n $Ns --timeout=300s
kubectl rollout status deployment/web -n $Ns --timeout=300s
Write-Host ""
kubectl get all,pvc,ingress -n $Ns

Write-Host ""
Write-Host "Deploiement termine. Acces a l'application :"
Write-Host "  - minikube        : minikube service web -n $Ns"
Write-Host "  - NodePort        : http://<IP du noeud>:30080   (IP : minikube ip)"
Write-Host "  - Ingress (bonus) : http://taskboard.local et https://taskboard.local (fichier hosts : voir README)"
Write-Host "Recette T1 a T9 : voir README, section Recette."
