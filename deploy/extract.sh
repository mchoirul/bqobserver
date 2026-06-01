#!/usr/bin/env bash
# GCS middleman — EXTRACT layer. Runs per-region extracts IN that region's location,
# OVERWRITING stable region-tagged parquet for each entity (jobs, slot_timeline,
# storage). Pairs with load.sh.
#
#   bash deploy/extract.sh <region>             # run all entities now
#   bash deploy/extract.sh <region> --schedule  # register scheduled queries (per entity)
#
# Naming convention (self-describing, stable -> overwritable, no archive):
#   gs://<bucket>/incoming/<entity>/region=<region>/<entity>__<region>__<NNNN>.parquet
# Export bucket must be co-located with <region>; different-location regions also need
# a Storage Transfer into gcs.hub_bucket. Cadence: settings.schedules.<entity> or schedule.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/deploy/lib.sh"        # SA / IMP[] / SAP[] (service-account impersonation)
REGION="${1:-}"; MODE="${2:-run}"
[ -z "$REGION" ] && { echo "usage: bash deploy/extract.sh <region> [--schedule]"; exit 1; }
ENTITIES=(jobs slot_timeline storage)

eval "$(python3 - "$ROOT" "$REGION" "${ENTITIES[@]}" <<'PY'
import sys, yaml, pathlib, shlex
root, region = pathlib.Path(sys.argv[1]), sys.argv[2]
entities = sys.argv[3:]
s = yaml.safe_load((root/"config"/"settings.yaml").read_text())
ing = yaml.safe_load((root/"config"/"ingestion.yaml").read_text())
r = (ing.get("regions") or {}).get(region)
if r is None:
    print(f"echo 'region {region} not in ingestion.yaml'; exit 1"); raise SystemExit
gcs = ing.get("gcs") or {}
default_sched = s.get("schedule", "every 3 hours"); overrides = s.get("schedules") or {}
out = {"admin_project": s["admin_project"], "region": region,
       "region_short": region.replace("region-", ""),
       "scope": r.get("scope", "organization"),
       "projects_sql": ",".join(f"'{p}'" for p in (r.get("projects") or [])),
       "on_demand_usd_per_tib": s["pricing"]["on_demand_usd_per_tib"],
       "bucket": r.get("gcs_bucket", gcs.get("hub_bucket", "my-bq-obs")),
       "extract_lookback_hours": gcs.get("extract_lookback_hours", 4)}
for e in entities:
    out[f"sched_{e}"] = overrides.get(e, default_sched)
for k, v in out.items():
    print(f"export {k}={shlex.quote(str(v))}")
PY
)"

echo ">> extract region=${region} scope=${scope} mode=${MODE}${SA:+ (run-as ${SA})}"
for entity in "${ENTITIES[@]}"; do
  GCS_URI="gs://${bucket}/incoming/${entity}/region=${region}/${entity}__${region}__*.parquet"
  SQL="$(sed -e "s|{admin_project}|${admin_project}|g" \
             -e "s|{region}|${region}|g" \
             -e "s|{projects_sql}|${projects_sql}|g" \
             -e "s|{on_demand_usd_per_tib}|${on_demand_usd_per_tib}|g" \
             -e "s|{extract_lookback_hours}|${extract_lookback_hours}|g" \
             -e "s|{gcs_uri}|${GCS_URI}|g" \
             "$ROOT/sql/export/${scope}/${entity}.sql")"
  sched_var="sched_${entity}"; SCHED="${!sched_var}"
  if [ "$MODE" = "--schedule" ]; then
    echo ">> schedule extract ${entity}@${region} (${SCHED}) -> ${GCS_URI}"
    bq mk --transfer_config --location="${region_short}" "${SAP[@]}" \
      --data_source=scheduled_query --display_name="extract_${region_short}_${entity}" \
      --schedule="${SCHED}" \
      --params="{\"query\":\"$(printf '%s' "$SQL" | python3 -c 'import json,sys;print(json.dumps(sys.stdin.read())[1:-1])')\"}"
  else
    echo ">> extract ${entity}@${region} -> ${GCS_URI}"
    printf '%s' "$SQL" | bq "${IMP[@]}" query --use_legacy_sql=false --location="${region_short}"
  fi
done
echo "done."
