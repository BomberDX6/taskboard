#!/usr/bin/env bash
# =============================================================================
# Crée le Secret "db-credentials" (exigence SEC-1).
# Le mot de passe n'est jamais écrit dans un fichier ni dans Git.
#
#   bash scripts/create-secret.sh            mot de passe aléatoire (32 caractères)
#   bash scripts/create-secret.sh --prompt   saisie masquée du mot de passe
#   bash scripts/create-secret.sh --force    remplace un Secret existant (voir avertissement)
#
# Idempotent : si le Secret existe déjà, le script ne change rien.
# =============================================================================
set -euo pipefail
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")/.."

NS="taskboard"
NAME="db-credentials"
MODE="random"
FORCE="false"

for arg in "$@"; do
  case "${arg}" in
    --prompt) MODE="prompt" ;;
    --force)  FORCE="true" ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "Option inconnue : ${arg}" >&2; exit 1 ;;
  esac
done

if ! kubectl get namespace "${NS}" >/dev/null 2>&1; then
  kubectl apply -f k8s/00-namespace.yaml
fi

if kubectl get secret "${NAME}" -n "${NS}" >/dev/null 2>&1; then
  if [ "${FORCE}" != "true" ]; then
    echo "Le Secret ${NAME} existe déjà dans ${NS} : rien à faire (--force pour le remplacer)."
    exit 0
  fi
  echo "ATTENTION : une base déjà initialisée garde son ANCIEN mot de passe."
  echo "            Après remplacement, repartez d'une base vide :"
  echo "            kubectl delete statefulset db -n ${NS} && kubectl delete pvc db-data-db-0 -n ${NS}"
  echo "            puis kubectl apply -f k8s/"
  kubectl delete secret "${NAME}" -n "${NS}"
fi

if [ "${MODE}" = "prompt" ]; then
  read -rsp "Mot de passe de la base (12 caractères minimum) : " PASSWORD; echo
  read -rsp "Confirmation : " CONFIRM; echo
  [ "${PASSWORD}" = "${CONFIRM}" ] || { echo "Les deux saisies diffèrent." >&2; exit 1; }
  [ "${#PASSWORD}" -ge 12 ] || { echo "Mot de passe trop court." >&2; exit 1; }
else
  PASSWORD="$(set +o pipefail; LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 32)"
fi

kubectl create secret generic "${NAME}" -n "${NS}" --from-literal=DB_PASSWORD="${PASSWORD}"
kubectl label secret "${NAME}" -n "${NS}" app=taskboard >/dev/null
unset PASSWORD CONFIRM

echo "Secret ${NAME} créé dans le namespace ${NS} (mot de passe non affiché)."
echo "Pour le lire si besoin :"
echo "  kubectl get secret ${NAME} -n ${NS} -o jsonpath='{.data.DB_PASSWORD}' | base64 -d"
