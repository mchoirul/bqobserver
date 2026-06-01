#!/usr/bin/env bash
# Creates the obs_* dataset, tables, views, and scheduled collection/rule jobs.
# Substitutes {placeholders} in SQL from config/settings.yaml + config/rules.yaml.
# Requires: bq, gcloud, python3 (pyyaml). Run from repo root.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/deploy/lib.sh"        # SA / SAP[] — scheduled queries run-as the SA; DDL runs as you

read_cfg() { python3 - "$@" <<'PY'
import sys, yaml, pathlib
root = pathlib.Path(sys.argv[1])
s = yaml.safe_load((root/"config"/"settings.yaml").read_text())
flat = {**s, **s["pricing"]}
flat["region_short"] = s["region"].replace("region-", "")
print("\n".join(f"{k}={v}" for k, v in flat.items() if not isinstance(v, (dict, list))))
PY
}
eval "$(read_cfg "$ROOT" | sed 's/^/export /')"

DS="${admin_project}:${obs_dataset}"
echo ">> datasets $DS + ${stg_dataset}"
bq --location="${region_short}" mk -f --dataset "$DS"
bq --location="${region_short}" mk -f --dataset "${admin_project}:${stg_dataset}"

echo ">> base tables"
bq query --use_legacy_sql=false "
  CREATE TABLE IF NOT EXISTS \`${admin_project}.${obs_dataset}.jobs\`
    (region STRING, project_id STRING, job_id STRING, reservation_id STRING, creation_date DATE,
     creation_time TIMESTAMP, start_time TIMESTAMP, end_time TIMESTAMP,
     job_duration_seconds INT64, job_type STRING, statement_type STRING,
     user_email STRING, state STRING, error_reason STRING,
     total_bytes_processed INT64, total_bytes_billed INT64, total_slot_ms INT64,
     est_on_demand_usd FLOAT64, cache_hit BOOL, has_where BOOL, query STRING)
  PARTITION BY creation_date CLUSTER BY project_id, user_email, reservation_id
  OPTIONS (partition_expiration_days = 396);   -- ~13 months, > 180d source retention
  CREATE TABLE IF NOT EXISTS \`${admin_project}.${stg_dataset}.stg_jobs\`
    (region STRING, project_id STRING, job_id STRING, reservation_id STRING, creation_date DATE,
     creation_time TIMESTAMP, start_time TIMESTAMP, end_time TIMESTAMP,
     job_duration_seconds INT64, job_type STRING, statement_type STRING,
     user_email STRING, state STRING, error_reason STRING,
     total_bytes_processed INT64, total_bytes_billed INT64, total_slot_ms INT64,
     est_on_demand_usd FLOAT64, cache_hit BOOL, has_where BOOL, query STRING);
  CREATE TABLE IF NOT EXISTS \`${admin_project}.${stg_dataset}.stg_slot\`
    (period_start TIMESTAMP, reservation_id STRING, period_slot_ms INT64, job_id STRING);
  CREATE TABLE IF NOT EXISTS \`${admin_project}.${stg_dataset}.stg_slot_agg\`
    (region STRING, period_hour TIMESTAMP, usage_date DATE, reservation_id STRING,
     avg_slots_used FLOAT64, jobs_active INT64);
  CREATE TABLE IF NOT EXISTS \`${admin_project}.${stg_dataset}.stg_storage\`
    (snapshot_date DATE, region STRING, project_id STRING, table_schema STRING, table_name STRING,
     total_rows INT64, total_logical_bytes INT64, active_logical_bytes INT64,
     long_term_logical_bytes INT64, total_physical_bytes INT64, active_physical_bytes INT64,
     long_term_physical_bytes INT64, time_travel_physical_bytes INT64,
     fail_safe_physical_bytes INT64, storage_last_modified_time TIMESTAMP);
  CREATE TABLE IF NOT EXISTS \`${admin_project}.${obs_dataset}.slot_timeline\`
    (region STRING, period_hour TIMESTAMP, usage_date DATE, reservation_id STRING,
     avg_slots_used FLOAT64, jobs_active INT64)
  PARTITION BY usage_date CLUSTER BY region, reservation_id
  OPTIONS (partition_expiration_days = 396);
  CREATE TABLE IF NOT EXISTS \`${admin_project}.${obs_dataset}.storage_daily\`
    (snapshot_date DATE, region STRING, project_id STRING, table_schema STRING, table_name STRING,
     total_rows INT64, total_logical_bytes INT64, active_logical_bytes INT64,
     long_term_logical_bytes INT64, total_physical_bytes INT64, active_physical_bytes INT64,
     long_term_physical_bytes INT64, time_travel_physical_bytes INT64,
     fail_safe_physical_bytes INT64, storage_last_modified_time TIMESTAMP)
  PARTITION BY snapshot_date OPTIONS (partition_expiration_days = 396);
  CREATE TABLE IF NOT EXISTS \`${admin_project}.${obs_dataset}.reservation_state\`
    (reservation_id STRING, baseline_slots INT64, ignore_idle_slots BOOL,
     edition STRING, autoscale_max_slots INT64, updated_at TIMESTAMP);
  CREATE TABLE IF NOT EXISTS \`${admin_project}.${obs_dataset}.assignment_state\`
    (assignment_id STRING, reservation_id STRING, job_type STRING,
     assignee_id STRING, assignee_type STRING, region STRING, updated_at TIMESTAMP);
  CREATE TABLE IF NOT EXISTS \`${admin_project}.${obs_dataset}.commitment_daily\`
    (snapshot_date DATE, region STRING, commitment_id STRING, commitment_plan STRING,
     edition STRING, slot_count INT64, state STRING)
  PARTITION BY snapshot_date OPTIONS (partition_expiration_days = 396);
  CREATE TABLE IF NOT EXISTS \`${admin_project}.${obs_dataset}.findings\`
    (detected_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP(), rule_id STRING, severity STRING,
     target STRING, summary STRING, detail STRING, observed FLOAT64, threshold FLOAT64,
     est_monthly_usd FLOAT64, remediation_sql STRING, remediation_cli STRING,
     status STRING DEFAULT 'open');
  CREATE TABLE IF NOT EXISTS \`${admin_project}.${obs_dataset}.action_log\`
    (executed_at TIMESTAMP, actor STRING, rule_id STRING, target STRING,
     action_type STRING, command STRING, dry_run BOOL, result STRING);
"

render() { sed -e "s|{admin_project}|${admin_project}|g" \
               -e "s|{obs_dataset}|${obs_dataset}|g" \
               -e "s|{stg_dataset}|${stg_dataset}|g" \
               -e "s|{region}|${region}|g" \
               -e "s|{region_short}|${region_short}|g" \
               -e "s|{active_storage_usd_per_gib_month}|${active_storage_usd_per_gib_month}|g" \
               -e "s|{long_term_storage_usd_per_gib_month}|${long_term_storage_usd_per_gib_month}|g" \
               -e "s|{slot_hour_usd}|${slot_hour_usd}|g" "$1"; }

echo ">> views"
for v in "$ROOT"/sql/views/*.sql; do render "$v" | bq query --use_legacy_sql=false; done

echo ">> scheduled COMMON collections (reservations/assignments/commitments, every ${schedule})"
for q in "$ROOT"/sql/collection/common/*.sql; do
  name="collect_common_$(basename "$q" .sql)"
  bq mk --transfer_config --location="${region_short}" "${SAP[@]}" \
    --data_source=scheduled_query --display_name="$name" \
    --schedule="${schedule}" \
    --params="{\"query\":\"$(render "$q" | python3 -c 'import json,sys;print(json.dumps(sys.stdin.read())[1:-1])')\"}"
done

echo
echo ">> Ingestion (jobs/slots/storage) is a SEPARATE layer. For each region in"
echo "   config/ingestion.yaml run:   bash deploy/ingest.sh <region>"
echo ">> Rules: bash deploy/rules.sh --schedule   (assembles enabled rules -> findings)"
echo "done."
