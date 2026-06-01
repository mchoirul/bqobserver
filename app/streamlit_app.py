"""Multi-page BigQuery observatory.

Page 1 (Highlight) is the one-page overview; pages 2-7 mirror Google's six
system_tables reports. Driven entirely by config/panels.yaml — add panels/pages
there. The shared filter bar feeds @start_ts/@regions/@projects into every page
except Job Comparison, which takes two job-ID inputs.
"""
import datetime as dt
import pathlib

import pandas as pd
import streamlit as st
import yaml

import auth
import bq

ROOT = pathlib.Path(__file__).resolve().parent.parent
CFG = yaml.safe_load((ROOT / "config" / "panels.yaml").read_text())
DOW = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

st.set_page_config(page_title=CFG["title"], layout="wide")

ACTOR = auth.require_login()                       # blocks until logged in; actor for action_log
SQL_OK = bool(bq.settings().get("allow_sql_actions", True))      # run sql remediations in-app
CANCEL_OK = bool(bq.settings().get("allow_cancel_actions", True))  # cancel jobs in-app
# cli remediations are always display-only in-app (operator runs them separately)

pages = {p["name"]: p for p in CFG["pages"]}
page_name = st.sidebar.radio(CFG["title"], list(pages))
page = pages[page_name]
st.title(page_name.lstrip("★ "))


def fmt(v, kind):
    if v is None or (isinstance(v, float) and pd.isna(v)):
        return "—"
    return {"usd": lambda x: f"${x:,.0f}", "int": lambda x: f"{x:,.0f}"}.get(kind, str)(v)


# ===== Job Comparison page (two job IDs, live queries) =====================
if page.get("mode") == "compare":
    c1, c2 = st.columns(2)
    job1 = c1.text_input("Job ID 1 (e.g. fast run)")
    job2 = c2.text_input("Job ID 2 (e.g. slow run)")
    if job1 and job2:
        for panel in page["panels"]:
            st.subheader(panel["title"])
            try:
                df = bq.run_two_job(panel["query"], job1, job2)
                if panel["query"].endswith("job_comparison_stats.sql") and not df.empty:
                    df = df.set_index("job_id").T          # jobs as columns, side by side
                st.dataframe(df, use_container_width=True)
            except Exception as exc:
                st.error(f"{panel['title']}: {exc}")
    else:
        st.info("Enter two job IDs to compare.")
    st.stop()


# ===== Filter bar (all other pages) ========================================
fb = CFG["filters"]
c1, c2, c3 = st.columns([2, 3, 3])
ikey = c1.radio(fb["interval"]["label"], list(fb["interval"]["options"]),
                index=list(fb["interval"]["options"]).index(fb["interval"]["default"]), horizontal=True)
start_ts = dt.datetime.utcnow() - dt.timedelta(hours=fb["interval"]["options"][ikey])
try:
    regions = c2.multiselect(fb["region"]["label"], bq.distinct(fb["region"]["options_from"]))
    projects = c3.multiselect(fb["project"]["label"], bq.distinct(fb["project"]["options_from"]))
except Exception as exc:
    regions, projects = [], []
    st.caption(f"⚠ filter options unavailable: {exc}")

dimension = None
if page.get("dimension_control"):
    dimension = st.selectbox("Break down by", ["job_type", "project_id", "reservation_id", "user_email"])

P = dict(start_ts=start_ts, regions=regions, projects=projects)
st.divider()


def scorecards(query_path):
    df = bq.run_filtered(query_path, **P)
    if df.empty:
        return
    row = df.iloc[0]
    cols = st.columns(len(df.columns))
    for col, name in zip(cols, df.columns):
        col.metric(name.replace("_", " "), fmt(row[name], "int" if "usd" not in name else "usd"))


# ===== panel renderers =====================================================
def r_query(panel):
    st.dataframe(bq.run_filtered(panel["query"], **P), use_container_width=True, hide_index=True)


def r_timeseries(panel):
    df = bq.run_filtered(panel["query"], **P)
    if not df.empty:
        st.line_chart(df.set_index(panel["x"])[panel["y"]])


def r_timeseries_dim(panel):
    df = bq.run_filtered(panel["query"], dimension=dimension, **P)
    if not df.empty:
        st.line_chart(df.pivot_table(index=panel["x"], columns=panel["series"], values=panel["y"]))


def r_heatmap(panel):
    df = bq.run_filtered(panel["query"], **P)
    if df.empty:
        return
    piv = df.pivot_table(index=panel["y"], columns=panel["x"], values=panel["value"], aggfunc="sum")
    piv = piv.reindex([d for d in DOW if d in piv.index])
    st.dataframe(piv.style.background_gradient(axis=None, cmap="Reds").format("{:.0f}"),
                 use_container_width=True)


def r_bars(panel):
    df = bq.query(bq.source_to_sql(panel["source"]))
    if not df.empty:
        st.bar_chart(df.set_index(panel["x"])[panel["y"]])


def r_findings(panel):
    df = bq.query(bq.source_to_sql(panel["source"], panel.get("order_by")))
    sev = {"high": "🔴", "medium": "🟠", "low": "🔵"}
    for _, row in df.iterrows():
        a, b, c = st.columns([6, 2, 3])
        a.markdown(f"{sev.get(row['severity'],'⚪')} **{row['summary']}**  \n{row['target']} · {row['detail']}")
        b.markdown(f"**${row['est_monthly_usd']:,.0f}/mo**")
        # sql is executable in-app (when enabled); cli is always display-only (run manually).
        if row.get("remediation_sql"):
            cmd, lang, executable = row["remediation_sql"], "sql", SQL_OK
        elif row.get("remediation_cli"):
            cmd, lang, executable = row["remediation_cli"], "bash", False
        else:
            cmd = None
        if cmd and executable and c.button("Review & apply", key=f"f{row.name}"):
            with st.expander("Confirm", expanded=True):
                st.code(cmd, language=lang)
                dry = st.checkbox("Dry run", value=True, key=f"d{row.name}")
                if st.button("Run", key=f"r{row.name}"):
                    st.text(bq.execute_action(actor=ACTOR, rule_id=row["rule_id"], target=row["target"],
                            action_type="sql", command=cmd, dry_run=dry))
        elif cmd and not executable and c.button("Show fix", key=f"f{row.name}"):
            with st.expander("Run this manually", expanded=True):
                st.code(cmd, language=lang)
                st.caption("Copy and run this yourself — not executed by the dashboard.")
        st.divider()


def r_jobs(panel):
    for _, row in bq.running_jobs().iterrows():
        a, b = st.columns([8, 2])
        a.markdown(f"`{row['job_id']}` · {row['user_email']} · "
                   f"{row['total_bytes_processed']/2**40:.2f} TiB · {row['running_s']}s")
        if panel.get("cancel") and CANCEL_OK and b.button("Cancel", key=f"c{row['job_id']}"):
            st.text(bq.execute_action(actor=ACTOR, rule_id="manual_cancel", target=row["job_id"],
                    action_type="cancel", command=row["job_id"], dry_run=False))


RENDERERS = {"query": r_query, "timeseries": r_timeseries, "timeseries_dim": r_timeseries_dim,
             "heatmap": r_heatmap, "bars": r_bars, "findings": r_findings, "jobs": r_jobs}


def render_panel(panel):
    title = panel["title"].replace("{dimension}", dimension or "")
    st.subheader(title)
    try:
        RENDERERS[panel["type"]](panel)
    except Exception as exc:
        st.error(f"panel '{title}' failed: {exc}")


# ===== page body ===========================================================
if page.get("scorecards"):
    try:
        scorecards(page["scorecards"])
    except Exception as exc:
        st.caption(f"⚠ scorecards: {exc}")

if page.get("kpis"):
    kcols = st.columns(len(page["kpis"]))
    for col, kpi in zip(kcols, page["kpis"]):
        try:
            df = bq.query(bq.source_to_sql(kpi["source"]))
            val = df[kpi["value"]].iloc[0] if not df.empty else None
            delta = f"{df[kpi['delta']].iloc[0]:+.0%}" if kpi.get("delta") and not df.empty else None
        except Exception:
            val, delta = None, None
        col.metric(kpi["label"], fmt(val, kpi.get("fmt")), delta=delta)

for item in page.get("panels", []):
    if "row" in item:
        for col, panel in zip(st.columns(len(item["row"])), item["row"]):
            with col:
                render_panel(panel)
    else:
        render_panel(item)
