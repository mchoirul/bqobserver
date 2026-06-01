"""BigQuery client, query rendering, parameter binding, action executor, audit log.

All data access + side effects live here so the UI layer stays thin and the
backend is reusable if the front-end is later swapped off Streamlit.
"""
from __future__ import annotations

import datetime as dt
import functools
import os
import pathlib

import pandas as pd
import yaml
from google.cloud import bigquery

ROOT = pathlib.Path(__file__).resolve().parent.parent

# Env overrides so one container image is portable: BQO_<KEY> overrides settings.<key>.
# Scalars (project/region/datasets/SA) override as strings; *_actions parse as booleans.
_ENV_STR = {"BQO_PROJECT": "admin_project", "BQO_REGION": "region",
            "BQO_OBS_DATASET": "obs_dataset", "BQO_STG_DATASET": "stg_dataset",
            "BQO_SERVICE_ACCOUNT": "service_account"}
_ENV_BOOL = {"BQO_ALLOW_SQL_ACTIONS": "allow_sql_actions",
             "BQO_ALLOW_CANCEL_ACTIONS": "allow_cancel_actions",
             "BQO_ALLOW_CLI_ACTIONS": "allow_cli_actions"}


def _as_bool(v: str) -> bool:
    return str(v).strip().lower() in ("1", "true", "yes", "on")


@functools.lru_cache(maxsize=1)
def settings() -> dict:
    s = yaml.safe_load((ROOT / "config" / "settings.yaml").read_text()) or {}
    for env, key in _ENV_STR.items():
        if os.environ.get(env) is not None:
            s[key] = os.environ[env]
    for env, key in _ENV_BOOL.items():
        if os.environ.get(env) is not None:
            s[key] = _as_bool(os.environ[env])
    if (s.get("admin_project") or "") in ("", "my-admin-project"):
        raise ValueError("config/settings.yaml is not configured: admin_project is the "
                         "placeholder 'my-admin-project'. Run ./install.sh or set BQO_PROJECT.")
    return s


@functools.lru_cache(maxsize=1)
def client() -> bigquery.Client:
    """BigQuery client. If settings.service_account is set, run as it via impersonation
    (no key files): the app's own ADC must hold roles/iam.serviceAccountTokenCreator on
    the SA. Empty service_account => plain ADC (your own identity)."""
    s = settings()
    sa = (s.get("service_account") or "").strip()
    if sa:
        import google.auth
        from google.auth import impersonated_credentials
        source, _ = google.auth.default()
        creds = impersonated_credentials.Credentials(
            source_credentials=source, target_principal=sa,
            target_scopes=["https://www.googleapis.com/auth/cloud-platform"])
        return bigquery.Client(project=s["admin_project"], credentials=creds)
    return bigquery.Client(project=s["admin_project"])


@functools.lru_cache(maxsize=1)
def _subs() -> dict:
    s = settings()
    flat = {**s, **s["pricing"]}
    flat["obs"] = f"{s['admin_project']}.{s['obs_dataset']}"
    return {k: str(v) for k, v in flat.items() if not isinstance(v, (dict, list))}


def render(sql: str) -> str:
    """Substitute {placeholders} (project, datasets, pricing, {obs} shorthand)."""
    out = sql.replace("{obs}", _subs()["obs"])
    for k, v in _subs().items():
        out = out.replace("{" + k + "}", v)
    return out


def _fqtn(name: str) -> str:
    s = settings()
    return f"`{s['admin_project']}.{s['obs_dataset']}.{name}`"


def source_to_sql(source: str, order_by: str | None = None) -> str:
    _, name = source.split(":", 1)
    sql = f"SELECT * FROM {_fqtn(name)}"
    return sql + (f" ORDER BY {order_by}" if order_by else "")


def query(sql: str) -> pd.DataFrame:
    return client().query(render(sql)).to_dataframe()


_DIMENSIONS = {"job_type", "project_id", "reservation_id", "user_email"}  # allowlist


def run_filtered(query_path: str, *, start_ts: dt.datetime, regions: list[str],
                 projects: list[str], dimension: str | None = None) -> pd.DataFrame:
    """Run a parameterized query file with the dashboard filter params.

    `dimension` (if given) is validated against an allowlist before substituting
    {dimension} — never raw user text, so this is not an injection vector.
    """
    sql = render((ROOT / "sql" / query_path).read_text())
    if dimension:
        if dimension not in _DIMENSIONS:
            raise ValueError(f"dimension {dimension!r} not allowed")
        sql = sql.replace("{dimension}", dimension)
    cfg = bigquery.QueryJobConfig(query_parameters=[
        bigquery.ScalarQueryParameter("start_ts", "TIMESTAMP", start_ts),
        bigquery.ArrayQueryParameter("regions", "STRING", regions or []),
        bigquery.ArrayQueryParameter("projects", "STRING", projects or []),
    ])
    return client().query(sql, job_config=cfg).to_dataframe()


def run_two_job(query_path: str, job1: str, job2: str) -> pd.DataFrame:
    """Run a Job Comparison query (live INFORMATION_SCHEMA) for two job IDs."""
    sql = render((ROOT / "sql" / query_path).read_text())
    cfg = bigquery.QueryJobConfig(query_parameters=[
        bigquery.ScalarQueryParameter("job1", "STRING", job1),
        bigquery.ScalarQueryParameter("job2", "STRING", job2),
    ])
    return client().query(sql, job_config=cfg).to_dataframe()


def distinct(sql_template: str) -> list[str]:
    """Filter option list, e.g. SELECT DISTINCT region FROM {obs}.jobs."""
    df = query(sql_template)
    return df.iloc[:, 0].dropna().tolist()


def running_jobs() -> pd.DataFrame:
    s = settings()
    return query(f"""
        SELECT job_id, user_email, total_bytes_processed,
               TIMESTAMP_DIFF(CURRENT_TIMESTAMP(), start_time, SECOND) AS running_s
        FROM `{s['admin_project']}.{s['region']}.INFORMATION_SCHEMA.JOBS_BY_PROJECT`
        WHERE state = 'RUNNING' ORDER BY running_s DESC
    """)


def _log_action(actor, rule_id, target, action_type, command, dry_run, result) -> None:
    client().insert_rows_json(_fqtn("action_log").strip("`"), [{
        "executed_at": dt.datetime.utcnow().isoformat(), "actor": actor,
        "rule_id": rule_id, "target": target, "action_type": action_type,
        "command": command, "dry_run": dry_run, "result": result,
    }])


def execute_action(*, actor, rule_id, target, action_type, command, dry_run=True) -> str:
    """Run a remediation. Always confirm/dry-run in the UI first. Logs every call."""
    if dry_run:
        _log_action(actor, rule_id, target, action_type, command, True, "dry-run")
        return f"DRY RUN — would execute:\n{command}"
    try:
        if action_type == "sql":
            if not settings().get("allow_sql_actions", True):
                result = "error: sql actions disabled (settings.allow_sql_actions=false)"
            else:
                client().query(command).result(); result = "ok: sql executed"
        elif action_type == "cancel":
            if not settings().get("allow_cancel_actions", True):
                result = "error: cancel actions disabled (settings.allow_cancel_actions=false)"
            else:
                client().cancel_job(command); result = f"ok: cancel requested for {command}"
        elif action_type == "cli":
            # cli remediations are display-only by design — never executed in-app (no shell
            # path as the service account). The operator runs the shown command manually.
            result = "error: cli remediations are display-only — run the command manually"
        else:
            result = f"error: unknown action_type {action_type}"
    except Exception as exc:
        result = f"error: {exc}"
    _log_action(actor, rule_id, target, action_type, command, False, result)
    return result
