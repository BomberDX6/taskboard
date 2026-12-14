#!/usr/bin/env bash
# =============================================================================
# Nettoyage : supprime tout le déploiement TaskBoard du cluster, DONNÉES
# COMPRISES (la suppression du namespace supprime aussi le PVC db-data-db-0).
#
#   bash scripts/cleanup.sh          demande confirmation
#   bash scripts/cleanup.sh --yes    sans confirmation
# =============================================================================
set -euo pipefail

NS="taskboard"

if [ "${1:-}" != "--yes" ]; then
  read -rp "Supprimer le namespace ${NS} et TOUTES ses données ? [o/N] " answer
  case "${answer}" in
    o|O|oui|OUI|y|Y) ;;
    *) echo "Annulé."; exit 0 ;;
  esac
fi

kubectl delete namespace "${NS}" --ignore-not-found --wait=true
echo "Namespace ${NS} supprimé."
echo
echo "Pour aller plus loin :"
echo "  - images locales  : docker image rm taskboard-web:1.0.0 taskboard-web:1.1.0"
echo "  - Docker Compose  : docker compose down -v"
echo "  - cluster minikube: minikube delete"
