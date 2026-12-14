#!/usr/bin/env bash
# =============================================================================
# Déploiement complet et reproductible de TaskBoard sur le cluster du
# contexte kubectl courant (minikube recommandé, voir README).
#
#   bash scripts/deploy.sh                construit l'image 1.0.0 puis déploie
#   bash scripts/deploy.sh --skip-build   déploie sans reconstruire l'image
#
# Étapes : vérifications -> image -> namespace -> Secret -> certificat TLS
#          -> kubectl apply -f k8s/ -> attente des Pods -> résumé
# =============================================================================
set -euo pipefail
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")/.."

NS="taskboard"
VERSION="1.0.0"
SKIP_BUILD="false"

for arg in "$@"; do
  case "${arg}" in
    --skip-build) SKIP_BUILD="true" ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    *) echo "Option inconnue : ${arg}" >&2; exit 1 ;;
  esac
done

step() { printf '\n==> %s\n' "$*"; }
fail() { printf 'ERREUR : %s\n' "$*" >&2; exit 1; }

step "1/7 Vérification des outils et du cluster"
for cmd in docker kubectl; do
  command -v "${cmd}" >/dev/null || fail "${cmd} introuvable dans le PATH"
done
docker info >/dev/null 2>&1 || fail "Docker ne répond pas (Docker Desktop est-il démarré ?)"
kubectl cluster-info >/dev/null 2>&1 || fail "cluster Kubernetes injoignable (lancez d'abord : minikube start --cni=calico)"
echo "Contexte kubectl : $(kubectl config current-context)"
echo "Docker           : $(docker version --format '{{.Server.Version}}')"
kubectl version 2>/dev/null | grep -E 'Client|Server' || true
if command -v minikube >/dev/null; then echo "minikube         : $(minikube version --short 2>/dev/null || true)"; fi

step "2/7 Image taskboard-web:${VERSION}"
if [ "${SKIP_BUILD}" = "true" ]; then
  echo "Construction ignorée (--skip-build)"
else
  bash scripts/build-image.sh "${VERSION}"
fi

step "3/7 Namespace ${NS}"
kubectl apply -f k8s/00-namespace.yaml

step "4/7 Secret db-credentials"
bash scripts/create-secret.sh

step "5/7 Certificat TLS auto-signé pour l'Ingress (bonus)"
if kubectl get secret taskboard-tls -n "${NS}" >/dev/null 2>&1; then
  echo "Secret taskboard-tls déjà présent"
elif command -v openssl >/dev/null; then
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "${TMP_DIR}"' EXIT
  if ! openssl req -x509 -nodes -newkey rsa:2048 -days 365 -subj "/CN=taskboard.local" \
        -addext "subjectAltName=DNS:taskboard.local" \
        -keyout "${TMP_DIR}/tls.key" -out "${TMP_DIR}/tls.crt" 2>/dev/null; then
    openssl req -x509 -nodes -newkey rsa:2048 -days 365 -subj "/CN=taskboard.local" \
      -keyout "${TMP_DIR}/tls.key" -out "${TMP_DIR}/tls.crt" 2>/dev/null
  fi
  kubectl create secret tls taskboard-tls -n "${NS}" --cert="${TMP_DIR}/tls.crt" --key="${TMP_DIR}/tls.key"
  kubectl label secret taskboard-tls -n "${NS}" app=taskboard tier=web >/dev/null
  echo "Certificat créé (la clé privée n'existe que dans le Secret, pas sur le disque)"
else
  echo "openssl absent : HTTPS ignoré (l'Ingress reste accessible en HTTP)"
fi

step "6/7 kubectl apply -f k8s/"
# Si le contrôleur Ingress NGINX est installé, il doit être prêt avant de
# recevoir l'Ingress (sinon son webhook de validation refuse l'objet).
if kubectl get deployment ingress-nginx-controller -n ingress-nginx >/dev/null 2>&1; then
  echo "Attente du contrôleur Ingress NGINX..."
  kubectl rollout status deployment/ingress-nginx-controller -n ingress-nginx --timeout=180s
fi
kubectl apply -f k8s/

step "7/7 Attente des Pods (premier lancement : téléchargement de PostgreSQL)"
kubectl rollout status statefulset/db -n "${NS}" --timeout=300s
kubectl rollout status deployment/web -n "${NS}" --timeout=300s
echo
kubectl get all,pvc,ingress -n "${NS}"

cat <<EOF

Déploiement terminé. Accès à l'application :
  - minikube          : minikube service web -n ${NS}
  - NodePort          : http://<IP du nœud>:30080   (IP : minikube ip)
  - Ingress (bonus)   : http://taskboard.local  et  https://taskboard.local
                        (ligne à ajouter dans le fichier hosts : voir README)
Recette T1 à T9 : voir README, section « Recette ».
EOF
