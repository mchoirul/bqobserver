#!/usr/bin/env bash
# One-time history backfill for a region, day by day over the JOBS retention window.
# Run BEFORE scheduling ingestion so the per-region watermark starts from real data.
#
#   bash deploy/backfill.sh <region> [DAYS]      # default 180
#
# Reads the region's scope/projects from config/ingestion.yaml (same as ingest.sh).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/deploy/lib.sh"        # SA / IMP[] / SAP[] (service-account impersonation)
REGION="${1:-}"
[ -z "$REGION" ] && { echo "usage: bash deploy/backfill.sh <region> [DAYS]"; exit 1; }
DAYS="${2:-180}"

eval "$(python3 - "$ROOT" "$REGION" <<'PY'
import sys, yaml, pathlib, shlex
root, region = pathlib.Path(sys.argv[1]), sys.argv[2]
s = yaml.safe_load((root/"config"/"settings.yaml").read_text())
ing = yaml.safe_load((root/"config"/"ingestion.yaml").read_text())
r = (ing.get("regions") or {}).get(region)
if r is None:
    print(f"echo 'region {region} not found in config/ingestion.yaml'; exit 1"); raise SystemExit
flat = {**s, **s["pricing"]}
flat["region"] = region
flat["region_short"] = region.replace("region-", "")
flat["scope"] = r.get("scope", "organization")
flat["projects_sql"] = ",".join(f"'{p}'" for p in (r.get("projects") or []))
for k, v in flat.items():
    if not isinstance(v, (dict, list)):
        print(f"export {k}={shlex.quote(str(v))}")
PY
)"

SRC="$ROOT/sql/backfill/${scope}/jobs_backfill.sql"
echo ">> backfill region=${REGION} scope=${scope} days=${DAYS}"
for i in $(seq 0 $((DAYS - 1))); do
  d=$(date -u -d "-${i} day" +%F 2>/dev/null || date -u -v-"${i}"d +%F)   # GNU or BSD date
  sed -e "s|{admin_project}|${admin_project}|g" \
      -e "s|{obs_dataset}|${obs_dataset}|g" \
      -e "s|{region}|${REGION}|g" \
      -e "s|{projects_sql}|${projects_sql}|g" \
      -e "s|{on_demand_usd_per_tib}|${on_demand_usd_per_tib}|g" \
      -e "s|{backfill_date}|${d}|g" \
      "$SRC" | bq "${IMP[@]}" query --use_legacy_sql=false --location="${region_short}"
done
echo "backfill done — now: bash deploy/ingest.sh ${REGION} --schedule"
