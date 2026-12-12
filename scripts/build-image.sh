#!/usr/bin/env bash
# =============================================================================
# Construit l'image taskboard-web:<VERSION> et la charge dans le cluster local
# (exigence DOC-5 : image versionnée, chargée dans le cluster).
#
# Usage :  bash scripts/build-image.sh [VERSION]        (défaut : 1.0.0)
# T9    :  bash scripts/build-image.sh 1.1.0
# =============================================================================
set -euo pipefail
export MSYS_NO_PATHCONV=1   # Git Bash sous Windows : ne pas réécrire les chemins
cd "$(dirname "$0")/.."

VERSION="${1:-1.0.0}"
IMAGE="taskboard-web:${VERSION}"

echo "==> Construction de ${IMAGE}"
docker build --build-arg APP_VERSION="${VERSION}" -t "${IMAGE}" app/

CONTEXT="$(kubectl config current-context 2>/dev/null || true)"
case "${CONTEXT}" in
  minikube*)
    echo "==> Chargement de ${IMAGE} dans minikube (profil ${CONTEXT})"
    minikube image load "${IMAGE}" -p "${CONTEXT}"
    ;;
  kind-*)
    echo "==> Chargement de ${IMAGE} dans kind (${CONTEXT#kind-})"
    kind load docker-image "${IMAGE}" --name "${CONTEXT#kind-}"
    ;;
  docker-desktop)
    echo "==> Kubernetes de Docker Desktop : l'image locale est directement utilisable"
    ;;
  *)
    echo "==> Contexte kubectl '${CONTEXT}' non reconnu : chargez l'image vous-même,"
    echo "    par exemple : minikube image load ${IMAGE}"
    ;;
esac

echo "Image prête : ${IMAGE}"
