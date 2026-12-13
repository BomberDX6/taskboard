#!/usr/bin/env bash
# =============================================================================
# Vérifie que le script SQL utilisé par Docker Compose (db/init/01-schema.sql)
# et celui de la ConfigMap Kubernetes (k8s/12-db-init-configmap.yaml) sont
# strictement identiques. Lancé par la CI ; utilisable en local :
#
#   bash scripts/check-db-init-sync.sh
# =============================================================================
set -euo pipefail
cd "$(dirname "$0")/.."

SQL_FILE="db/init/01-schema.sql"
CM_FILE="k8s/12-db-init-configmap.yaml"

# Extrait le bloc "01-schema.sql: |" de la ConfigMap en retirant l'indentation YAML (4 espaces).
extracted="$(awk '
  found { if ($0 == "") print ""; else print substr($0, 5) }
  /^  01-schema\.sql: \|$/ { found = 1 }
' "${CM_FILE}")"

if [ "${extracted}" == "$(cat "${SQL_FILE}")" ]; then
  echo "OK : ${SQL_FILE} et ${CM_FILE} contiennent le même SQL."
else
  echo "ERREUR : le SQL diffère entre ${SQL_FILE} et ${CM_FILE} :" >&2
  diff <(printf '%s\n' "${extracted}") "${SQL_FILE}" >&2 || true
  exit 1
fi
