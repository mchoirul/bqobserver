#!/usr/bin/env bash
# Ingestion layer — SEPARATE from deploy.sh. Collect one region into the region-tagged
# store. Run once per region you want; re-running adds/refreshes that region only
# (watermark + MERGE are scoped to the region, so regions don't interfere).
#
#   bash deploy/ingest.sh <region>              # run the ingestion now (in <region>)
#   bash deploy/ingest.sh <region> --schedule   # register hourly scheduled queries
#
# Region must be listed in config/ingestion.yaml (which sets its scope + projects).
# NOTE: for a region that is a DIFFERENT BigQuery location than your obs dataset,
# this must run in that location and land in a region-local table; a consolidation
# copy then brings it into the canonical store (SPEC §1a). Same-location is direct.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/deploy/lib.sh"        # SA / IMP[] / SAP[] (service-account impersonation)
REGION="${1:-}"
[ -z "$REGION" ] && { echo "usage: bash deploy/ingest.sh <region> [--schedule]"; exit 1; }
MODE="${2:-run}"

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
flat["overlap_minutes"] = ing.get("overlap_minutes", 30)
flat["scan_bound_days"] = ing.get("scan_bound_days", 2)
flat["schedule"] = s.get("schedule", "every 1 hours")
for k, v in flat.items():
    if not isinstance(v, (dict, list)):
        print(f"export {k}={shlex.quote(str(v))}")
PY
)"

render() { sed -e "s|{admin_project}|${admin_project}|g" \
               -e "s|{obs_dataset}|${obs_dataset}|g" \
               -e "s|{stg_dataset}|${stg_dataset}|g" \
               -e "s|{region}|${region}|g" \
               -e "s|{projects_sql}|${projects_sql}|g" \
               -e "s|{overlap_minutes}|${overlap_minutes}|g" \
               -e "s|{scan_bound_days}|${scan_bound_days}|g" \
               -e "s|{on_demand_usd_per_tib}|${on_demand_usd_per_tib}|g" "$1"; }

SRC="$ROOT/sql/collection/${scope}"
echo ">> ingest region=${region} scope=${scope} mode=${MODE}"

for q in "$SRC"/jobs.sql "$SRC"/slot_timeline.sql "$SRC"/storage_daily.sql; do
  base="$(basename "$q" .sql)"
  if [ "$MODE" = "--schedule" ]; then
    bq mk --transfer_config --location="${region_short}" "${SAP[@]}" \
      --data_source=scheduled_query --display_name="ingest_${region_short}_${base}" \
      --schedule="${schedule}" \
      --params="{\"query\":\"$(render "$q" | python3 -c 'import json,sys;print(json.dumps(sys.stdin.read())[1:-1])')\"}"
  else
    render "$q" | bq "${IMP[@]}" query --use_legacy_sql=false --location="${region_short}"
  fi
done
echo "done. (first-time: run backfill.sh before scheduling so the watermark starts from real data)"
