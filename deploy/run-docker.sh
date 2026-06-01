#!/usr/bin/env bash
# Run the dashboard as a Docker container on your own VM (or laptop) — same image as Cloud Run.
# Identity comes from the host (no key files):
#   * GCE VM  -> set the VM's attached service account = the dashboard SA (ADC via metadata).
#   * non-GCP -> set BQO_SERVICE_ACCOUNT in .env to impersonate it (your base ADC needs
#                roles/iam.serviceAccountTokenCreator on the SA); your ~/.config/gcloud is
#                mounted automatically below.
#
#   cp .env.example .env      # then edit BQO_PROJECT etc.
#   $EDITOR config/auth.yaml  # change the default password
#   bash deploy/run-docker.sh [--build]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
IMAGE="${BQO_IMAGE:-bq-observatory:latest}"
PORT="${BQO_PORT:-8080}"

[ -f .env ] || { echo "no .env — copy .env.example to .env and edit it first"; exit 1; }

if [ "${1:-}" = "--build" ] || ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo ">> building $IMAGE"
  docker build -t "$IMAGE" "$ROOT"
fi

# Mount your ADC if present (ignored on a GCE VM, which uses the metadata server instead).
ADC_MOUNT=()
[ -d "$HOME/.config/gcloud" ] && ADC_MOUNT=(-v "$HOME/.config/gcloud:/home/appuser/.config/gcloud:ro")

echo ">> http://localhost:${PORT}  (Ctrl-C to stop)"
exec docker run --rm -p "${PORT}:8080" \
  --env-file .env \
  -v "$ROOT/config/auth.yaml:/app/config/auth.yaml:ro" \
  "${ADC_MOUNT[@]}" \
  "$IMAGE"
