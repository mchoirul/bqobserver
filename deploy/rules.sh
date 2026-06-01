#!/usr/bin/env bash
# Rule evaluation — assembles every ENABLED rule in config/rules.yaml into one
# reconciling MERGE that refreshes the findings table:
#   * new finding            -> INSERT as 'open'
#   * still-firing open one   -> UPDATE metrics (kept open)
#   * no-longer-firing open   -> DELETE (resolved)
#   * user-dismissed          -> left untouched (never re-opened)
#
#   bash deploy/rules.sh             # evaluate now
#   bash deploy/rules.sh --schedule  # register scheduled query (cadence: schedules.rules or schedule)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/deploy/lib.sh"        # SA / IMP[] / SAP[] (service-account impersonation)
MODE="${1:-run}"

eval "$(python3 - "$ROOT" <<'PY'
import sys, yaml, pathlib, shlex
s = yaml.safe_load((pathlib.Path(sys.argv[1])/"config"/"settings.yaml").read_text())
print(f"export region_short={shlex.quote(s['region'].replace('region-',''))}")
sched = (s.get('schedules') or {}).get('rules', s.get('schedule', 'every 3 hours'))
print(f"export sched_rules={shlex.quote(sched)}")
PY
)"

SQL="$(python3 - "$ROOT" <<'PY'
import sys, yaml, pathlib
root = pathlib.Path(sys.argv[1])
s = yaml.safe_load((root/"config"/"settings.yaml").read_text())
rules = yaml.safe_load((root/"config"/"rules.yaml").read_text())
g = {"admin_project": s["admin_project"], "obs_dataset": s["obs_dataset"],
     "region": s["region"], "region_short": s["region"].replace("region-", ""), **s["pricing"]}

selects = []
for rule in rules.get("rules", []):
    if not rule.get("enabled"):
        continue
    sql = (root/"sql"/"rules"/f"{rule['id']}.sql").read_text().strip().rstrip(";")
    local = {**g, **(rule.get("params") or {})}
    for k, v in local.items():
        sql = sql.replace("{" + k + "}", str(v))
    selects.append(f"(\n{sql}\n)")

P, D = g["admin_project"], g["obs_dataset"]
if not selects:
    print(f"SELECT 'no rules enabled in config/rules.yaml' AS note")
else:
    union = "\n  UNION ALL\n".join(selects)
    print(f"""MERGE `{P}.{D}.findings` T
USING (
{union}
) S
ON T.rule_id = S.rule_id AND T.target = S.target
WHEN MATCHED AND T.status = 'open' THEN UPDATE SET
  detected_at = CURRENT_TIMESTAMP(), severity = S.severity, summary = S.summary,
  detail = S.detail, observed = S.observed, threshold = S.threshold,
  est_monthly_usd = S.est_monthly_usd, remediation_sql = S.remediation_sql,
  remediation_cli = S.remediation_cli
WHEN NOT MATCHED THEN INSERT
  (detected_at, rule_id, severity, target, summary, detail, observed, threshold,
   est_monthly_usd, remediation_sql, remediation_cli, status)
  VALUES (CURRENT_TIMESTAMP(), S.rule_id, S.severity, S.target, S.summary, S.detail,
          S.observed, S.threshold, S.est_monthly_usd, S.remediation_sql, S.remediation_cli, 'open')
WHEN NOT MATCHED BY SOURCE AND T.status = 'open' THEN DELETE;""")
PY
)"

if [ "$MODE" = "--schedule" ]; then
  echo ">> scheduling rule evaluation (${sched_rules})"
  bq mk --transfer_config --location="${region_short}" "${SAP[@]}" \
    --data_source=scheduled_query --display_name="eval_rules" \
    --schedule="${sched_rules}" \
    --params="{\"query\":\"$(printf '%s' "$SQL" | python3 -c 'import json,sys;print(json.dumps(sys.stdin.read())[1:-1])')\"}"
else
  echo ">> evaluating rules -> findings"
  printf '%s' "$SQL" | bq "${IMP[@]}" query --use_legacy_sql=false --location="${region_short}"
fi
echo "done."
