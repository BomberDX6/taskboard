#!/usr/bin/env bash
# =============================================================================
# Interroge l'application en boucle et affiche quel Pod répond, avec quelle
# version. Sert à montrer pendant la soutenance :
#   - la répartition de charge entre les réplicas (APP-6) ;
#   - l'absence d'interruption quand on supprime un Pod web (T5) ;
#   - le passage progressif de la version 1.0.0 à 1.1.0 (T9).
#
# Usage : bash scripts/watch.sh <URL>
#   URL : celle affichée par « minikube service web -n taskboard --url »
#         ou http://taskboard.local avec l'Ingress
# Ctrl+C affiche le bilan (requêtes réussies / en échec).
# =============================================================================
set -uo pipefail

URL="${1:-}"
if [ -z "${URL}" ]; then
  echo "Usage : bash scripts/watch.sh <URL>     (ex. : http://192.168.49.2:30080)" >&2
  exit 1
fi
URL="${URL%/}"

ok=0
ko=0
trap 'printf "\nBilan : %d requêtes réussies, %d en échec\n" "${ok}" "${ko}"; exit 0' INT

echo "Requêtes vers ${URL}/api/info toutes les 0,5 s (Ctrl+C pour arrêter)"
while true; do
  # Nouvelle connexion TCP à chaque appel : le Service peut choisir un autre Pod.
  response="$(curl -s -m 2 -w '\n%{http_code}' "${URL}/api/info" 2>/dev/null)"
  code="${response##*$'\n'}"
  body="${response%$'\n'*}"
  now="$(date +%H:%M:%S)"
  if [ "${code}" = "200" ]; then
    ok=$((ok + 1))
    pod="$(printf '%s' "${body}" | sed -n 's/.*"pod":"\([^"]*\)".*/\1/p')"
    version="$(printf '%s' "${body}" | sed -n 's/.*"version":"\([^"]*\)".*/\1/p')"
    printf '%s  200  pod=%-34s version=%s\n' "${now}" "${pod}" "${version}"
  else
    ko=$((ko + 1))
    printf '%s  %s  ÉCHEC\n' "${now}" "${code:-000}"
  fi
  sleep 0.5
done
