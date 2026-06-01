#!/usr/bin/env bash
# Deploy the dashboard to Cloud Run — same image as deploy/run-docker.sh.
# Runs as a dedicated dashboard service account (ADC = that SA, no keys); auth.yaml is
# served from Secret Manager; BQO_* env vars configure it. Form auth gates the public URL.
#
# Required (env or prompted):  DASHBOARD_SA  — service account the service runs as
# Optional env: CLOUDRUN_REGION (us-central1), AR_REPO (bq-observatory),
#               SERVICE (bq-observatory), AUTH_SECRET (bqo-auth)
#
# Access is gated by the in-app form (config/auth.yaml). For stronger access control,
# deploy with --no-allow-unauthenticated and front the service with Identity-Aware Proxy.
#
#   bash deploy/cloudrun.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
command -v gcloud >/dev/null || { echo "gcloud not found"; exit 2; }

# Refuse to ship the shipped default credential ('changeme'). Set a real password first.
[ -f "$ROOT/config/auth.yaml" ] || { echo "missing config/auth.yaml — create it (see app/auth.py)"; exit 1; }
DEFAULT_HASH="$(python3 -c "import hashlib;print(hashlib.sha256(b'changeme').hexdigest())")"
if grep -q "$DEFAULT_HASH" "$ROOT/config/auth.yaml"; then
  echo "ERROR: config/auth.yaml still uses the default password ('changeme'). Set a real one:"
  echo "  python -c \"import hashlib;print('sha256:'+hashlib.sha256(b'NEWPASS').hexdigest())\""
  echo "paste it as the admin user's value in config/auth.yaml, then re-run."
  exit 1
fi

# Project/region/datasets come from config/settings.yaml (same idiom as the other scripts).
eval "$(python3 - "$ROOT" <<'PY'
import sys, yaml, pathlib, shlex
s = yaml.safe_load((pathlib.Path(sys.argv[1])/"config"/"settings.yaml").read_text())
out = {"PROJECT": s["admin_project"], "BQO_REGION": s["region"],
       "BQO_OBS_DATASET": s["obs_dataset"], "BQO_STG_DATASET": s["stg_dataset"]}
for k, v in out.items():
    print(f"export {k}={shlex.quote(str(v))}")
PY
)"

CLOUDRUN_REGION="${CLOUDRUN_REGION:-us-central1}"
AR_REPO="${AR_REPO:-bq-observatory}"
SERVICE="${SERVICE:-bq-observatory}"
AUTH_SECRET="${AUTH_SECRET:-bqo-auth}"
DASHBOARD_SA="${DASHBOARD_SA:-}"
[ -z "$DASHBOARD_SA" ] && { read -r -p "Dashboard service account email: " DASHBOARD_SA </dev/tty; }
IMAGE="${CLOUDRUN_REGION}-docker.pkg.dev/${PROJECT}/${AR_REPO}/${SERVICE}:latest"

echo ">> Artifact Registry repo ${AR_REPO} (${CLOUDRUN_REGION})"
gcloud artifacts repositories describe "$AR_REPO" --location="$CLOUDRUN_REGION" --project="$PROJECT" >/dev/null 2>&1 \
  || gcloud artifacts repositories create "$AR_REPO" --repository-format=docker \
       --location="$CLOUDRUN_REGION" --project="$PROJECT"

echo ">> build via Cloud Build -> ${IMAGE}"
gcloud builds submit "$ROOT" --tag "$IMAGE" --project="$PROJECT"

echo ">> auth secret ${AUTH_SECRET} (from config/auth.yaml)"
gcloud secrets describe "$AUTH_SECRET" --project="$PROJECT" >/dev/null 2>&1 \
  || gcloud secrets create "$AUTH_SECRET" --replication-policy=automatic --project="$PROJECT"
# Seed an initial version only if the secret has none (don't clobber a rotated password).
if ! gcloud secrets versions list "$AUTH_SECRET" --project="$PROJECT" --format='value(name)' 2>/dev/null | grep -q .; then
  gcloud secrets versions add "$AUTH_SECRET" --data-file="$ROOT/config/auth.yaml" --project="$PROJECT"
fi

echo ">> deploy Cloud Run service ${SERVICE} (runs as ${DASHBOARD_SA})"
gcloud run deploy "$SERVICE" \
  --image="$IMAGE" --project="$PROJECT" --region="$CLOUDRUN_REGION" \
  --service-account="$DASHBOARD_SA" \
  --set-env-vars="BQO_PROJECT=${PROJECT},BQO_REGION=${BQO_REGION},BQO_OBS_DATASET=${BQO_OBS_DATASET},BQO_STG_DATASET=${BQO_STG_DATASET},BQO_ALLOW_CLI_ACTIONS=false" \
  --set-secrets="/app/config/auth.yaml=${AUTH_SECRET}:latest" \
  --cpu=1 --memory=1Gi \
  --session-affinity --timeout=3600 --min-instances=1 \
  --allow-unauthenticated

echo ">> URL:"
gcloud run services describe "$SERVICE" --project="$PROJECT" --region="$CLOUDRUN_REGION" \
  --format='value(status.url)'
