#!/usr/bin/env bash
# GCS middleman — LOAD layer. Runs in the HUB location. For each entity, loads the
# current per-region parquet from gs://<hub_bucket>/incoming/<entity>/** into staging
# (OVERWRITE) and MERGEs into the consolidated table. No archiving (extracts overwrite
# stable names). Pairs with extract.sh.
#
#   bash deploy/load.sh             # run all entities now
#   bash deploy/load.sh --schedule  # register scheduled queries (per entity, hub location)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/deploy/lib.sh"        # SA / IMP[] / SAP[] (service-account impersonation)
MODE="${1:-run}"
ENTITIES=(jobs slot_timeline storage)

eval "$(python3 - "$ROOT" "${ENTITIES[@]}" <<'PY'
import sys, yaml, pathlib, shlex
root = pathlib.Path(sys.argv[1]); entities = sys.argv[2:]
s = yaml.safe_load((root/"config"/"settings.yaml").read_text())
ing = yaml.safe_load((root/"config"/"ingestion.yaml").read_text())
gcs = ing.get("gcs") or {}
default_sched = s.get("schedule", "every 3 hours"); overrides = s.get("schedules") or {}
out = {"admin_project": s["admin_project"], "obs_dataset": s["obs_dataset"],
       "stg_dataset": s["stg_dataset"], "region_short": s["region"].replace("region-", ""),
       "hub_bucket": gcs.get("hub_bucket", "my-bq-obs")}
for e in entities:
    out[f"sched_{e}"] = overrides.get(e, default_sched)
for k, v in out.items():
    print(f"export {k}={shlex.quote(str(v))}")
PY
)"

for entity in "${ENTITIES[@]}"; do
  SQL="$(sed -e "s|{admin_project}|${admin_project}|g" \
             -e "s|{obs_dataset}|${obs_dataset}|g" \
             -e "s|{stg_dataset}|${stg_dataset}|g" \
             -e "s|{hub_bucket}|${hub_bucket}|g" \
             "$ROOT/sql/load/${entity}.sql")"
  sched_var="sched_${entity}"; SCHED="${!sched_var}"
  if [ "$MODE" = "--schedule" ]; then
    echo ">> schedule load ${entity} (${SCHED}) from gs://${hub_bucket}/incoming/${entity}/**"
    bq mk --transfer_config --location="${region_short}" "${SAP[@]}" \
      --data_source=scheduled_query --display_name="load_${entity}_from_gcs" \
      --schedule="${SCHED}" \
      --params="{\"query\":\"$(printf '%s' "$SQL" | python3 -c 'import json,sys;print(json.dumps(sys.stdin.read())[1:-1])')\"}"
  else
    echo ">> load ${entity} -> ${obs_dataset} (MERGE)"
    printf '%s' "$SQL" | bq "${IMP[@]}" query --use_legacy_sql=false --location="${region_short}"
  fi
done
echo "done."
