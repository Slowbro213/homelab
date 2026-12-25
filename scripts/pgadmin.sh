#!/usr/bin/env bash
# Sablier starts pgAdmin on a visit and adopts manual starts for idle expiry.
# A manual stop retains pgadmin-data. A new request will wake it again.
set -euo pipefail

case "${1:-}" in
  start) replicas=1 ;;
  stop) replicas=0 ;;
  status) replicas=status ;;
  *) echo "Usage: $0 {start|stop|status}" >&2; exit 2 ;;
esac

ssh -F /dev/null -o BatchMode=yes -o ConnectTimeout=8 \
  -i "${SSH_KEY:-$HOME/.ssh/id_ed25519}" \
  "${SSH_USER:-slowking}@${CONTROL_NODE:-192.168.1.31}" bash -s -- "$replicas" <<'REMOTE'
set -euo pipefail
if [[ $1 != status ]]; then
  kubectl -n pgadmin scale deployment/pgadmin --replicas="$1"
  kubectl -n pgadmin rollout status deployment/pgadmin --timeout=3m
fi
kubectl -n pgadmin get deployment/pgadmin pvc/pgadmin-data
REMOTE
