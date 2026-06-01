#!/usr/bin/env bash
# bq-observatory installer — clone the repo, then:  ./install.sh
#
# Prompts for GCP project, region, BigQuery datasets, and the service account to run as,
# writes config/settings.yaml + config/ingestion.yaml, checks IAM permissions for BOTH the
# running user and the service account (report-only), and sets up the Python env.
#
# Non-interactive: set any of these env vars to skip the matching prompt:
#   BQO_PROJECT BQO_REGION BQO_OBS_DATASET BQO_STG_DATASET BQO_SERVICE_ACCOUNT
#   BQO_SCOPE BQO_PROJECTS BQO_GCS_BUCKET
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"
B="\033[1m"; G="\033[32m"; Y="\033[33m"; R="\033[31m"; RST="\033[0m"
say() { printf "${B}%s${RST}\n" "$*"; }

# ---- 1. preflight ----------------------------------------------------------
say "==> Checking prerequisites"
need() { command -v "$1" >/dev/null || { echo "${R}missing:${RST} $1 — install it and re-run"; exit 1; }; }
need gcloud; need bq; need python3
python3 -c 'import yaml' 2>/dev/null || { echo "${R}missing:${RST} python3 'pyyaml' (pip install pyyaml)"; exit 1; }

ACCOUNT="$(gcloud config get-value account 2>/dev/null || true)"
[ -z "$ACCOUNT" ] && { echo "${R}No active gcloud account.${RST} Run: gcloud auth login"; exit 1; }
gcloud auth application-default print-access-token >/dev/null 2>&1 || {
  echo "${Y}No Application Default Credentials.${RST} Run: gcloud auth application-default login"; exit 1; }
echo "  gcloud account: ${ACCOUNT}"

# ---- 2. prompts ------------------------------------------------------------
ask() {  # ask ENV_VAR "Question" "default" -> echoes chosen value
  local envn="$1" q="$2" def="$3" cur="${!1:-}" ans
  if [ -n "$cur" ]; then echo "$cur"; return; fi
  if [ ! -t 0 ] && [ ! -e /dev/tty ]; then echo "$def"; return; fi
  read -r -p "$q [$def]: " ans </dev/tty || ans=""
  echo "${ans:-$def}"
}
say "==> Configuration"
DEF_PROJECT="$(gcloud config get-value project 2>/dev/null || true)"
PROJECT="$(ask BQO_PROJECT 'Admin GCP project (runs queries, holds obs_* + raw)' "${DEF_PROJECT:-my-project}")"
REGION="$(ask BQO_REGION 'BigQuery region' 'region-us')"
OBS="$(ask BQO_OBS_DATASET 'Observatory dataset (curated store)' 'obs')"
STG="$(ask BQO_STG_DATASET 'Staging dataset' 'obs_stg')"
SA="$(ask BQO_SERVICE_ACCOUNT 'Service account email to run as (blank = use your ADC)' '')"
SCOPE="$(ask BQO_SCOPE 'Ingestion scope (organization|project)' 'organization')"
PROJECTS=""
if [ "$SCOPE" = "project" ]; then
  PROJECTS="$(ask BQO_PROJECTS 'Project IDs to collect (comma-separated)' "$PROJECT")"
fi
BUCKET="$(ask BQO_GCS_BUCKET 'GCS hub bucket for the cross-region path (blank = direct ingest)' '')"

# ---- 3. validate -----------------------------------------------------------
say "==> Validating"
gcloud projects describe "$PROJECT" >/dev/null 2>&1 || { echo "${R}cannot access project${RST} $PROJECT"; exit 1; }
echo "  project ok: $PROJECT"
if [ -n "$SA" ]; then
  gcloud iam service-accounts describe "$SA" >/dev/null 2>&1 \
    || echo "  ${Y}warning:${RST} service account $SA not found or not visible (continuing)"
fi

# ---- 4. write config (backing up any existing) -----------------------------
say "==> Writing config/"
for f in settings.yaml ingestion.yaml; do
  [ -f "config/$f" ] && cp "config/$f" "config/$f.bak" && echo "  backed up config/$f -> config/$f.bak"
done
python3 - "$ROOT" "$PROJECT" "$REGION" "$OBS" "$STG" "$SA" "$SCOPE" "$PROJECTS" "$BUCKET" <<'PY'
import sys, pathlib
root, project, region, obs, stg, sa, scope, projects, bucket = (sys.argv[1:10] + [""]*9)[:9]
cfg = pathlib.Path(root) / "config"

(cfg / "settings.yaml").write_text(f"""\
# Global config (dashboard + shared). Written by install.sh — edit freely.
admin_project: {project}
region: {region}
obs_dataset: {obs}
stg_dataset: {stg}
service_account: "{sa}"          # run-as identity; empty = your own ADC. App impersonates it (no keys).
schedule: "every 3 hours"
schedules:
  storage: "every 24 hours"

pricing:
  on_demand_usd_per_tib: 6.25
  slot_hour_usd: 0.04
  active_storage_usd_per_gib_month: 0.02
  long_term_storage_usd_per_gib_month: 0.01
  active_physical_usd_per_gib_month: 0.04
  long_term_physical_usd_per_gib_month: 0.02

billing_model: auto

# Which remediations the dashboard may EXECUTE in-app (cli is display-only regardless).
allow_sql_actions: true
allow_cancel_actions: true
allow_cli_actions: false
""")

plist = [p.strip() for p in projects.split(",") if p.strip()]
proj_yaml = "[" + ", ".join(plist) + "]" if plist else "[]"
gcs_block = (f"""
gcs:
  hub_bucket: {bucket}
  extract_lookback_hours: 4
""" if bucket else """
# gcs:                       # set a hub_bucket to enable the GCS cross-region path
#   hub_bucket: my-bq-obs
#   extract_lookback_hours: 4
""")
(cfg / "ingestion.yaml").write_text(f"""\
# Ingestion layer config — written by install.sh. Add more regions as needed.
regions:
  {region}:
    scope: {scope}            # organization | project
    projects: {proj_yaml}     # required when scope = project

overlap_minutes: 30
scan_bound_days: 2
{gcs_block}""")
print("  wrote config/settings.yaml and config/ingestion.yaml")
PY

# ---- 5. permission check (report-only) -------------------------------------
say "==> Checking IAM permissions (report-only)"
bash "$ROOT/deploy/check_permissions.sh" --warn-only || true

# ---- 6. python env ---------------------------------------------------------
say "==> Python environment (.venv)"
if [ ! -d "$ROOT/.venv" ]; then python3 -m venv "$ROOT/.venv"; fi
"$ROOT/.venv/bin/pip" install -q --upgrade pip
"$ROOT/.venv/bin/pip" install -q -r "$ROOT/requirements.txt"
echo "  deps installed into .venv"

# ---- 7. next steps ---------------------------------------------------------
say "==> Done. Next steps:"
cat <<EOF
  1. Resolve any MISSING permissions above (commands are printed inline).
  2. Provision + seed + schedule:
       bash deploy/deploy.sh
       bash deploy/backfill.sh ${REGION}
       bash deploy/extract.sh ${REGION} --schedule && bash deploy/load.sh --schedule
         (or the direct path:  bash deploy/ingest.sh ${REGION} --schedule)
       bash deploy/rules.sh --schedule
  3. Launch the dashboard:
       .venv/bin/streamlit run app/streamlit_app.py
EOF

if [ -t 0 ] && [ -e /dev/tty ]; then
  read -r -p "Run 'deploy/deploy.sh' now to create datasets/tables/views? [y/N]: " go </dev/tty || go=""
  case "${go:-N}" in [yY]*) bash "$ROOT/deploy/deploy.sh";; *) echo "  skipped — run it when ready.";; esac
fi
