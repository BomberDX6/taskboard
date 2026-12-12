#!/usr/bin/env bash
# =============================================================================
# Analyse de vulnérabilités des images (bonus DOC-7) avec Trivy.
# Trivy tourne dans un conteneur : rien à installer.
# Les rapports sont écrits dans docs/securite/ pour être commentés dans le rapport.
#
# Usage :  bash scripts/scan-image.sh [VERSION]        (défaut : 1.0.0)
# =============================================================================
set -euo pipefail
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")/.."

VERSION="${1:-1.0.0}"
TRIVY_IMAGE="aquasec/trivy:0.77.0"
OUT_DIR="docs/securite"
mkdir -p "${OUT_DIR}"

scan() {
  local image="$1" output="$2"
  echo "==> Analyse de ${image} -> ${output}"
  docker run --rm \
    -v /var/run/docker.sock:/var/run/docker.sock \
    -v trivy-cache:/root/.cache/ \
    "${TRIVY_IMAGE}" image --scanners vuln,secret --severity HIGH,CRITICAL --no-progress "${image}" \
    | tee "${output}"
}

scan "taskboard-web:${VERSION}" "${OUT_DIR}/trivy-taskboard-web-${VERSION}.txt"
scan "postgres:16.16-alpine"    "${OUT_DIR}/trivy-postgres-16.16-alpine.txt"

echo
echo "Rapports écrits dans ${OUT_DIR}/ : commentez-les dans le rapport (section sécurité)."
