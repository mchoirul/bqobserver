#!/usr/bin/env bash
# Shared service-account helpers for the deploy scripts.
#   source "$ROOT/deploy/lib.sh"
#
# Reads config/settings.yaml: service_account (optional). When set:
#   - manual `bq query` runs impersonate the SA   -> use:  bq "${IMP[@]}" query ...
#     (so a manual run uses the SAME identity the scheduled jobs will, and validates it)
#   - scheduled queries are created to RUN AS the SA -> use: bq mk --transfer_config "${SAP[@]}" ...
#     (created as you; the user needs roles/iam.serviceAccountUser on the SA)
# Empty service_account => IMP/SAP are empty arrays => pure ADC (original behavior).
#
# Exposes:  SA (email or ""),  IMP[] (impersonation flag),  SAP[] (run-as flag)
_LIB_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SA="$(python3 - "$_LIB_ROOT" <<'PY'
import sys, yaml, pathlib
s = yaml.safe_load((pathlib.Path(sys.argv[1])/"config"/"settings.yaml").read_text()) or {}
print((s.get("service_account") or "").strip())
PY
)"
IMP=(); SAP=()
if [ -n "$SA" ]; then
  IMP=(--impersonate_service_account="$SA")
  SAP=(--service_account_name="$SA")
fi
