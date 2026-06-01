#!/usr/bin/env bash
# Report-only IAM permission check for bq-observatory. Verifies BOTH principals:
#   * the running USER  — can create datasets/tables/scheduled-queries + impersonate the SA
#   * the SERVICE ACCOUNT — has the data-plane perms (checked by impersonating it)
# against deploy/permissions.yaml, scoped to config/ingestion.yaml (org vs project, GCS).
#
#   bash deploy/check_permissions.sh             # exit 1 if any required perm is MISSING
#   bash deploy/check_permissions.sh --warn-only # always exit 0 (report only)
#
# Makes no IAM changes — prints exactly what is missing and the gcloud command to fix it.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
command -v gcloud >/dev/null || { echo "gcloud not found on PATH"; exit 2; }

python3 - "$ROOT" "$@" <<'PY'
import os, sys, subprocess, json, pathlib, yaml

root = pathlib.Path(sys.argv[1])
warn_only = "--warn-only" in sys.argv[2:]

s    = yaml.safe_load((root/"config"/"settings.yaml").read_text()) or {}
ing  = yaml.safe_load((root/"config"/"ingestion.yaml").read_text()) or {}
PERM = yaml.safe_load((root/"deploy"/"permissions.yaml").read_text()) or {}

project = s["admin_project"]
sa      = (s.get("service_account") or "").strip()
dash_sa = os.environ.get("BQO_DASHBOARD_SA", "").strip()   # dashboard's run-as SA (optional)
bucket  = ((ing.get("gcs") or {}).get("hub_bucket") or "").strip()

regions = ing.get("regions") or {}
scopes, proj_list = set(), []
for r in regions.values():
    sc = (r or {}).get("scope", "organization"); scopes.add(sc)
    if sc == "project":
        proj_list += ((r or {}).get("projects") or [])
proj_list = sorted(set(proj_list))

def gcloud(args, timeout=60):
    try:
        o = subprocess.run(["gcloud"] + args, capture_output=True, text=True, timeout=timeout)
        return o.returncode, o.stdout, o.stderr
    except Exception as e:
        return 1, "", str(e)

def test_iam(kind, rid, perms, impersonate=None):
    """Return (granted_set | None, err). None = could not determine."""
    base = {"project": ["projects"], "organization": ["organizations"]}.get(kind)
    if base is None:
        return None, f"unsupported kind {kind}"
    cmd = base + ["test-iam-permissions", rid, "--permissions=" + ",".join(perms), "--format=json"]
    if impersonate:
        cmd.append("--impersonate-service-account=" + impersonate)
    rc, so, se = gcloud(cmd)
    if rc != 0:
        return None, (se.strip().splitlines() or ["error"])[-1]
    try:
        return set(json.loads(so).get("permissions", [])), None
    except Exception as e:
        return None, str(e)

user_email = (gcloud(["config", "get-value", "account"])[1] or "").strip()
org_id = None
rc, so, _ = gcloud(["projects", "get-ancestors", project, "--format=json"])
if rc == 0:
    try:
        org_id = next((a["id"] for a in json.loads(so) if a.get("type") == "organization"), None)
    except Exception:
        org_id = None

# Can the user impersonate the SA? (authoritative for getAccessToken; gates SA-side checks)
can_imp = False
if sa:
    can_imp = gcloud(["auth", "print-access-token", "--impersonate-service-account=" + sa])[0] == 0

# Read SA IAM policy once (for the user's actAs check; best-effort).
sa_bindings = []
if sa:
    rc, so, _ = gcloud(["iam", "service-accounts", "get-iam-policy", sa, "--format=json"])
    if rc == 0:
        try: sa_bindings = json.loads(so).get("bindings", [])
        except Exception: sa_bindings = []

def user_has_role(roles):
    m = "user:" + user_email
    return any(b.get("role") in roles and m in (b.get("members") or []) for b in sa_bindings)

missing, unknown = [], []   # (member, role, resource_kind, resource_id)
GREEN, RED, YEL, RST = "\033[32m", "\033[31m", "\033[33m", "\033[0m"

def row(status, perm, role=""):
    tag = {"GRANTED": GREEN + "GRANTED" + RST, "MISSING": RED + "MISSING" + RST,
           "UNKNOWN": YEL + "UNKNOWN" + RST}[status]
    print(f"  {tag}  {perm}" + (f"   -> {role}" if status != "GRANTED" and role else ""))

def emit(status, member, perm, role, kind, rid):
    row(status, perm, role)
    if status == "MISSING": missing.append((member, role, kind, rid))
    if status == "UNKNOWN": unknown.append((member, role, kind, rid))

def check_group(member, perms_entries, kind, rid, impersonate=None, header=""):
    if header: print(header)
    plist = [e["perm"] for e in perms_entries]
    granted, err = test_iam(kind, rid, plist, impersonate=impersonate)
    if granted is None:
        for e in perms_entries:
            emit("UNKNOWN", member, e["perm"], e["role"], kind, rid)
        print(f"    (could not test: {err})")
        return
    for e in perms_entries:
        emit("GRANTED" if e["perm"] in granted else "MISSING", member, e["perm"], e["role"], kind, rid)

print(f"\n=== bq-observatory permission check ===")
print(f"project={project}  region scopes={sorted(scopes)}  service_account={sa or '(none, using your ADC)'}")
if bucket: print(f"gcs hub_bucket={bucket}")

# ---- USER ----
print(f"\n== Running user: {user_email or '(unknown)'} ==")
u = PERM["user"]
check_group("user:" + user_email, u["project"]["perms"], "project", project,
            header=f"[project: {project}]")
if sa:
    print(f"[service account: {sa}]")
    for e in u["service_account"]["perms"]:
        if e["perm"] == "iam.serviceAccounts.getAccessToken":
            emit("GRANTED" if can_imp else "MISSING", "user:" + user_email, e["perm"], e["role"], "service_account", sa)
        else:  # actAs — best-effort via policy bindings
            ok = user_has_role({"roles/iam.serviceAccountUser", "roles/owner"})
            emit("GRANTED" if ok else ("UNKNOWN" if not sa_bindings else "MISSING"),
                 "user:" + user_email, e["perm"], e["role"], "service_account", sa)

# ---- SERVICE ACCOUNT ----
if not sa:
    print("\n(no service_account configured — the app/jobs run as your ADC above; skipping SA checks)")
else:
    print(f"\n== Service account: {sa} (checked by impersonation) ==")
    if not can_imp:
        print(f"  {YEL}UNKNOWN{RST}  cannot impersonate the SA — grant the running user")
        print(f"           roles/iam.serviceAccountTokenCreator on {sa}, then re-run.")
        for grp in ("project", "reservations", "gcs"):
            for e in PERM["service_account"].get(grp, {}).get("perms", []):
                unknown.append(("serviceAccount:" + sa, e["role"], "x", "x"))
    else:
        m = "serviceAccount:" + sa
        check_group(m, PERM["service_account"]["project"]["perms"], "project", project,
                    impersonate=sa, header=f"[project: {project}]")
        check_group(m, PERM["service_account"]["reservations"]["perms"], "project", project,
                    impersonate=sa, header=f"[reservations @ {project}]")
        if "organization" in scopes:
            print(f"[organization: {org_id or '(not found)'}]  (scope=organization)")
            if org_id:
                check_group(m, PERM["service_account"]["scope_organization"]["perms"],
                            "organization", org_id, impersonate=sa)
            else:
                for e in PERM["service_account"]["scope_organization"]["perms"]:
                    emit("UNKNOWN", m, e["perm"], e["role"], "organization", "ORG_ID")
                print("    (no organization ancestor found / no access to resolve it)")
        for p in proj_list:  # scope=project: test each project
            check_group(m, PERM["service_account"]["scope_project"]["perms"], "project", p,
                        impersonate=sa, header=f"[project (scope=project): {p}]")
        if bucket:
            print(f"[gcs bucket: gs://{bucket}]")
            rc, _, se = gcloud(["storage", "ls", f"gs://{bucket}", "--impersonate-service-account=" + sa], timeout=60)
            gentries = PERM["service_account"]["gcs"]["perms"]
            if rc == 0:
                for e in gentries:
                    if e["perm"] == "storage.objects.create":
                        emit("UNKNOWN", m, e["perm"], e["role"], "gcs", bucket)  # not write-probed
                    else:
                        emit("GRANTED", m, e["perm"], e["role"], "gcs", bucket)
                print(f"    (list/get probed OK; create not write-probed — needs roles/storage.objectAdmin)")
            else:
                for e in gentries:
                    emit("MISSING", m, e["perm"], e["role"], "gcs", bucket)
                print(f"    (cannot list bucket as SA: {se.strip().splitlines()[-1] if se.strip() else 'error'})")

# ---- DASHBOARD SA (optional; set BQO_DASHBOARD_SA) ----
if dash_sa:
    print(f"\n== Dashboard service account: {dash_sa} (checked by impersonation) ==")
    can_imp_d = gcloud(["auth", "print-access-token", "--impersonate-service-account=" + dash_sa])[0] == 0
    if not can_imp_d:
        print(f"  {YEL}UNKNOWN{RST}  cannot impersonate {dash_sa} — grant yourself")
        print(f"           roles/iam.serviceAccountTokenCreator on it, then re-run.")
        for grp in ("project", "cancel", "sql"):
            for e in PERM["dashboard"].get(grp, {}).get("perms", []):
                unknown.append(("serviceAccount:" + dash_sa, e["role"], "x", "x"))
    else:
        m = "serviceAccount:" + dash_sa
        check_group(m, PERM["dashboard"]["project"]["perms"], "project", project,
                    impersonate=dash_sa, header=f"[project: {project}]  (baseline — view + write action_log)")
        check_group(m, PERM["dashboard"]["cancel"]["perms"], "project", project,
                    impersonate=dash_sa, header="[cancel — only if allow_cancel_actions]")
        check_group(m, PERM["dashboard"]["sql"]["perms"], "project", project,
                    impersonate=dash_sa, header="[sql/cold_table — only if allow_sql_actions, on monitored datasets]")
else:
    print("\n(no BQO_DASHBOARD_SA set — skipping dashboard-SA check; set it to verify the "
          "Cloud Run / VM dashboard identity)")

# ---- FIX SUGGESTIONS ----
def fix_cmd(member, role, kind, rid):
    if " " in role or role.startswith("custom"):  # e.g. custom bqoDashboardActor (bigquery.jobs.update)
        return f"# create a custom role granting {role} and bind it to {member} on {kind}:{rid}"
    if kind == "project":          return f"gcloud projects add-iam-policy-binding {rid} --member='{member}' --role='{role}'"
    if kind == "organization":     return f"gcloud organizations add-iam-policy-binding {rid} --member='{member}' --role='{role}'"
    if kind == "service_account":  return f"gcloud iam service-accounts add-iam-policy-binding {rid} --member='{member}' --role='{role}'"
    if kind == "gcs":              return f"gcloud storage buckets add-iam-policy-binding gs://{rid} --member='{member}' --role='{role}'"
    return f"# grant {role} to {member} ({kind}:{rid})"

if missing:
    print(f"\n{RED}Missing permissions — grant these roles (deduplicated):{RST}")
    for c in sorted({fix_cmd(*x) for x in missing if x[2] != 'x'}):
        print("  " + c)
if unknown:
    print(f"\n{YEL}Could not verify (resolve access / token-creator, then re-run):{RST} "
          f"{len(unknown)} permission(s).")
if not missing and not unknown:
    print(f"\n{GREEN}All required permissions granted.{RST}")

sys.exit(1 if (missing and not warn_only) else 0)
PY
