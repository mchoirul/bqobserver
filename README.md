# bq-observatory

A hackable, single-pane **observability + cost-optimization** framework for BigQuery —
a "poor man's Datadog for BigQuery." It adopts the SQL behind Google's
[`bigquery-utils/dashboards/system_tables`](https://github.com/GoogleCloudPlatform/bigquery-utils/tree/master/dashboards/system_tables)
reports (Apache-2.0), **drops Looker Studio**, and adds an optimization layer that
turns metrics into **findings with one-click remediations**, all in a Streamlit app.

- All six Google reports reproduced as pages, **plus** a star Highlight overview — see [PARITY.md](PARITY.md).
- Ingestion, detection, and dashboard are all driven by **declarative config**, not code.
- Engineering detail (ingestion correctness, region handling, naming) lives in [SPEC.md](SPEC.md).

---

## 1. How it works (four layers)

Diagrams: [`docs/architecture.mermaid`](docs/architecture.mermaid) (data flow),
[`docs/schema.mermaid`](docs/schema.mermaid) (tables).

```
INFORMATION_SCHEMA --> Ingestion --> Consolidated raw --> Serving --> Streamlit app
(per region)          (GCS path      (region-tagged       (views,       (7 pages,
                       or direct)     BigQuery tables)      queries,      filters,
                                                            rules)        actions)
              ^ config/ drives ingestion . serving . app ^
```

| Layer | Where | Purpose |
|---|---|---|
| **Config** | `config/` | Declarative control plane — everything reads from it |
| **Ingestion** | `deploy/` + `sql/{collection,export,load,backfill}/` | Pull `INFORMATION_SCHEMA` per region, consolidate into raw |
| **Serving** | `sql/{views,rules,queries}/` | Curated views, findings, filterable query results |
| **App** | `app/` | 7-page Streamlit UI; reads serving, writes actions to audit log |

---

## 2. Folder structure

```
bq-observatory/
├── install.sh                <- interactive installer (run this first)
├── README.md  SPEC.md  PARITY.md  requirements.txt
├── docs/                     architecture.mermaid . schema.mermaid
├── config/                   <- declarative control plane
│   ├── settings.yaml         global: project, datasets, service_account, pricing, schedule
│   ├── ingestion.yaml        regions to collect . per-region scope/projects . GCS bucket
│   ├── panels.yaml           the 7-page dashboard definition
│   └── rules.yaml            which optimization rules are on + thresholds
├── deploy/                   <- operational scripts
│   ├── deploy.sh             one-time setup: datasets, tables, views, common snapshots
│   ├── extract.sh            GCS EXTRACT — per region/entity -> GCS parquet (org|project scope)
│   ├── load.sh               GCS LOAD — GCS -> staging -> MERGE into raw
│   ├── ingest.sh             direct ingestion alternative (no GCS)
│   ├── backfill.sh           one-time history seed, per region
│   ├── rules.sh              evaluate rules -> findings (reconciling MERGE)
│   ├── lib.sh                shared service-account impersonation helpers
│   ├── permissions.yaml      declarative IAM permission manifest (per principal)
│   └── check_permissions.sh  report-only IAM check for user + service account
├── sql/
│   ├── collection/{org,project,common}/   direct-path ingestion SQL
│   ├── export/{org,project}/ . load/      GCS-path EXPORT (per scope) and LOAD per entity
│   ├── backfill/{org,project}/            one-day backfill
│   ├── views/                v_daily_cost . v_slot_utilization_hourly
│   ├── rules/                no_partition_filter . idle_reservation . cold_table -> findings
│   └── queries/              25 read-time parameterized dashboard queries
└── app/
    ├── streamlit_app.py      7-page renderer + filter bar + inline actions
    └── bq.py                 BigQuery client, query rendering, param binding, action executor + audit
```

---

## 3. Configuration

Edit YAML, not code:

- **`settings.yaml`** — `admin_project`, `region`, `obs_dataset`/`stg_dataset`,
  `service_account` (run-as identity; empty = your ADC), `pricing` (incl. physical-storage
  rates), `allow_cli_actions`, and `schedule` (default `every 3 hours`, with per-feed
  overrides under `schedules:`, e.g. storage every 24h). `./install.sh` writes this for you.
- **`ingestion.yaml`** — `regions:` map; each region sets `scope` (`organization` vs
  `project`) and, for project scope, its `projects:` list. Plus the `gcs:` block
  (`hub_bucket`, `extract_lookback_hours`).
- **`panels.yaml`** — the dashboard: pages, KPIs, panels, and the filter bar.
- **`rules.yaml`** — which detections run, severities, and thresholds.

---

## 4. Install & run

```bash
git clone <repo-url> bq-observatory && cd bq-observatory
./install.sh
```

`install.sh` prompts for the **GCP project, region, datasets, and service account to run
as**, writes `config/settings.yaml` + `config/ingestion.yaml`, **checks IAM permissions for
both your user and the service account** (report-only — see §6), and sets up `.venv`.
Prerequisites: `gcloud` (authenticated, with `gcloud auth application-default login`), `bq`,
`python3` + `pyyaml`. It can run unattended by setting `BQO_*` env vars (see the script
header).

Then provision, seed, schedule, and launch:

```bash
bash deploy/deploy.sh                        # datasets, tables, views, common snapshots
bash deploy/backfill.sh region-us            # seed history (run per region)

# Ingestion — GCS middleman (standard):
bash deploy/extract.sh region-us --schedule  # per region; runs in that region
bash deploy/load.sh --schedule               # consolidate all regions (runs in hub)
#   ...or the direct alternative (same-location only):  bash deploy/ingest.sh region-us --schedule

bash deploy/rules.sh --schedule              # findings populated on schedule
.venv/bin/streamlit run app/streamlit_app.py
```

Run `extract.sh`/`backfill.sh` once per region listed in `ingestion.yaml`. Re-run
`bash deploy/check_permissions.sh` any time to re-verify access.

**Operations.** How the scheduler runs (it's BigQuery's Data Transfer Service — no
infrastructure to host), the run-once-then-managed lifecycle, monitoring, and how to change
cadence: see **[RUNBOOK.md](RUNBOOK.md)**.

**Service-account model.** When `settings.service_account` is set, the app **impersonates**
it (no key files — your ADC needs `roles/iam.serviceAccountTokenCreator` on the SA) and
scheduled queries **run as** it. Leave it empty to use your own ADC throughout.

---

## 5. Permissions & IAM roles

`deploy/check_permissions.sh` (run by the installer, re-runnable any time) verifies these
**report-only** — it never changes IAM, it prints what's missing and the exact
`gcloud add-iam-policy-binding` to fix it. The raw permissions live in
`deploy/permissions.yaml`; the roles that bundle them:

**Running user** (whoever runs `install.sh` / the deploy scripts):

| Need | Permissions | Role | Resource |
|---|---|---|---|
| Create datasets / tables / run setup queries | `bigquery.datasets.create`, `bigquery.tables.create`, `bigquery.jobs.create` | `roles/bigquery.admin` | admin project |
| Create scheduled queries | `bigquery.transfers.update` | `roles/bigquery.admin` (or `roles/bigquerydatatransfer.admin`) | admin project |
| Impersonate the service account | `iam.serviceAccounts.getAccessToken` | `roles/iam.serviceAccountTokenCreator` | the service account |
| Let scheduled jobs run as the SA | `iam.serviceAccounts.actAs` | `roles/iam.serviceAccountUser` | the service account |

**Scheduler service account** (the data-plane run-as identity; checked by impersonating it):

| Need | Permissions | Role | Resource |
|---|---|---|---|
| Run queries | `bigquery.jobs.create` | `roles/bigquery.jobUser` | admin project |
| Read/write the `obs_*` store | `bigquery.tables.getData` / `updateData` | `roles/bigquery.dataEditor` | `obs` + `obs_stg` datasets |
| Read `INFORMATION_SCHEMA` org-wide (`scope: organization`) | `bigquery.jobs.listAll` | `roles/bigquery.resourceViewer` | **organization** |
| Read `INFORMATION_SCHEMA` per project (`scope: project`) | `bigquery.jobs.listAll` | `roles/bigquery.resourceViewer` | **each listed project** |
| Reservation snapshots + `idle_reservation` remediation | `bigquery.reservations.list` / `update` | `roles/bigquery.resourceAdmin` | admin project |
| Cancel-job remediation | `bigquery.jobs.update` | `roles/bigquery.resourceAdmin` | admin project / org |
| GCS path only (when a `hub_bucket` is set) | `storage.objects.create` / `get` / `list` | `roles/storage.objectAdmin` | hub bucket |

**Dashboard service account** (separate, when hosting the UI — see §11; checked by
impersonation when you set `BQO_DASHBOARD_SA`):

| Need | Permissions | Role | Resource |
|---|---|---|---|
| Run read queries (+ `sql` remediation jobs) | `bigquery.jobs.create` | `roles/bigquery.jobUser` | admin project |
| Read curated tables **+ write `obs.action_log`** | `bigquery.tables.getData` / `updateData` | `roles/bigquery.dataEditor` | **`obs` dataset only** |
| "Running queries" panel | `bigquery.jobs.listAll` | `roles/bigquery.resourceViewer` | admin project |
| Cancel jobs — *only if* `allow_cancel_actions` | `bigquery.jobs.update` | **custom role** (`bigquery.jobs.update`) | admin project |
| `cold_table` `sql` fix — *only if* `allow_sql_actions` | `bigquery.tables.update` | `roles/bigquery.dataEditor` | **monitored datasets** (broad) |

The dashboard SA needs **no** `resourceAdmin`, reservation, or `storage` roles — `cli`
remediations are display-only in the UI. The scheduler SA's **minimal read-only bundle** is
`roles/bigquery.jobUser` + `roles/bigquery.dataEditor` (on `obs_*`) +
`roles/bigquery.resourceViewer`; add `roles/bigquery.resourceAdmin` only for reservation/
cancel remediations and `roles/storage.objectAdmin` only for the GCS path.

> **Least privilege — grant `dataEditor` at the dataset, not the project.** Binding
> `roles/bigquery.dataEditor` via *project* IAM lets the SA edit/delete **every** dataset in
> the project. Grant it on the **`obs` dataset** only (dataset access controls), e.g.
> `bq add-iam-policy-binding --member=serviceAccount:<sa> --role=roles/bigquery.dataEditor <project>:obs`.
> (The scheduler SA's `resourceAdmin` is broad too — a custom role with just `jobs.update` +
> `reservations.*` is tighter if you want to harden further.)

---

## 6. Security requirements

The app can **take action as the service account** (run SQL, cancel jobs, and run shell
`cli` commands), so treat it as a privileged surface:

- **Least privilege.** Use a dedicated SA (not a shared/default one) and grant only the
  roles in §5. Prefer org-level `roles/bigquery.resourceViewer` **only** when
  `scope: organization`; for `scope: project`, grant per project instead of org-wide.
- **No service-account keys.** Auth is impersonation-only — do not create or download SA
  JSON keys. Restrict who can impersonate by granting
  `roles/iam.serviceAccountTokenCreator` on the SA to a minimal set of operators (not at
  project level).
- **The app executes remediations.** It runs `sql` and `cancel` actions *as its SA*
  (`app/bq.py:execute_action`), gated by `allow_sql_actions` / `allow_cancel_actions`; `cli`
  remediations are **always display-only** — the backend refuses to execute them, so there is
  no shell path as the SA (the UI shows the command to run manually). Therefore: (a) anyone
  with dashboard access effectively holds its SA's privileges — give the **hosted** dashboard
  a **separate, narrower SA** (§5) than the scheduler; (b) all actions default to **dry-run**
  and require explicit confirmation.
- **Access / form auth.** When hosted (§11), access is gated by a username/password form
  (`config/auth.yaml`, hashed). This is deliberately simple — it is *not* a substitute for
  network controls: prefer fronting the service with **IAP / SSO / VPN**, keep it on HTTPS
  (Cloud Run provides TLS), change the default password, and store it via Secret Manager
  (Cloud Run) rather than baking it into an image.
- **Accountability.** Every action (including dry-runs) is written to `obs.action_log` with
  actor, command, and result — keep this table and restrict who can delete from it.
- **Data sensitivity.** `obs.jobs` stores full query text and `user_email`; lock down read
  access to the `obs_*` datasets (and the GCS hub bucket, if used) to authorized analysts —
  query bodies can contain sensitive literals.
- **Secrets & VCS.** Run on ADC / Workload Identity (no static credentials in the repo). The
  shipped `.gitignore` already excludes `config/auth.yaml` (the password hash), `.env`, and
  `config/*.bak`; uncomment the lines there to also ignore `config/settings.yaml` /
  `ingestion.yaml` (which hold project/SA identifiers) if you publish this repo. The Docker
  image likewise omits `config/auth.yaml` (via `.dockerignore`) — it's supplied at runtime by
  Secret Manager (Cloud Run) or a volume mount (VM).

---

## 7. Ingestion model

**GCS as the middleman (standard).** Each region exports `INFORMATION_SCHEMA` to GCS
parquet; one loader consolidates into raw. This is required for multi-region (BigQuery
is region-local — a query reading a region can only write tables in that region; the
only cross-region hop allowed is a GCS object copy) and gives a replayable raw zone.

Naming convention (stable -> overwritable, so no archiving):

```
gs://<bucket>/incoming/<entity>/region=<region>/<entity>__<region>__<NNNN>.parquet
   entity = jobs | slot_timeline | storage      <NNNN> = export shard
```

**Correctness.** Extracts pull a trailing window; the load-side `MERGE` on
`job_id + region` dedups, so extract/load are order-independent and self-healing. The
direct path uses a per-region watermark (`MAX(end_time) WHERE region=...`) so a busy
region never suppresses a quiet one. PARQUET preserves types across the round-trip.

**Scope.** `organization` reads `JOBS_BY_ORGANIZATION` (needs org `resourceViewer`);
`project` loops the project list via `JOBS_BY_PROJECT` (needs only per-project access).
**Both the direct and the GCS paths support both scopes** — `extract.sh` picks
`sql/export/{org,project}/` from each region's `scope`.

---

## 8. Dashboard

Seven pages (sidebar), all driven by a top filter bar (region / project / interval —
`3h`/`6h`/`12h`/`1w`):

- **Highlight** — KPIs, slot usage, top-N, reservation & storage, findings, running queries.
- **Daily / Hourly Utilization** — slot-days/hours, by-dimension breakdown, heatmap.
- **Reservation Utilization** — assignments, utilization & type, commitments timeline.
- **Job Execution** — scorecards + per-job table.
- **Job Errors** — error scorecards, by project / reason / multi-dimension.
- **Job Comparison** — two job IDs -> side-by-side stats, stage analyzer, concurrency.

**Actions.** Findings carry `remediation_sql`/`remediation_cli`; for `sql` the app renders a
"Review & apply" button that previews, **dry-runs by default**, executes (as the configured
service account), and writes every action to `obs.action_log`. `cancel` is gated by
`allow_cancel_actions`; **shell `cli` remediations are display-only** — shown for you to run
manually, never executed in-app. Keep the SA least-privilege — see §6 Security.

---

## 9. Data model

Region-tagged BigQuery tables in `obs` (dashboard reads these); transient staging in
`obs_stg`. See [`docs/schema.mermaid`](docs/schema.mermaid).

| Table | Holds |
|---|---|
| `jobs` | one row per completed job (partitioned by date, clustered) |
| `slot_timeline` | hourly slots used per reservation |
| `storage_daily` | daily storage snapshot (logical/physical, short/long-term) |
| `reservation_state` . `assignment_state` . `commitment_daily` | reservation capacity, assignments, commitments |
| `findings` | open/dismissed optimization findings + remediations |
| `action_log` | audit trail of executed remediations |

Relationships are logical join keys (`reservation_id`, `rule_id`); BigQuery enforces none.

---

## 10. Notes & honest gaps

- Physical-storage rates are configurable in `settings.yaml`
  (`active_physical_usd_per_gib_month` / `long_term_physical_usd_per_gib_month`);
  defaults are GCP list price (~2x logical) — set your contract rates.
- `deploy.sh` provisions a single region; multi-region adds per-region datasets + a
  GCS Storage Transfer into `hub_bucket` (SPEC sections 1 and 1a).
- Nothing has run against live BigQuery yet — a dry-run against a real project is the
  natural next step (`./install.sh` checks the permissions that run will need).

Adopted SQL retains Google's Apache-2.0 license headers.

---

## 11. Dashboard hosting (VM or Cloud Run)

The data plane is serverless (scheduled queries — see [RUNBOOK.md](RUNBOOK.md)); only the
Streamlit dashboard needs a host. It ships as **one portable image** (`Dockerfile`) you run
on a VM or Cloud Run. It runs as its **own service account** (§5, separate from the
scheduler), gated by **form auth** (`config/auth.yaml`).

**Capability split.** The hosted dashboard writes `action_log`, runs `sql` remediations, and
cancels jobs in-app; `cli`/reservation remediations are **display-only** (it shows the
`bq update --slots …` command to run yourself), so the image carries no gcloud SDK. Toggle
`sql`/`cancel` in `settings.yaml` (or `BQO_ALLOW_*_ACTIONS`): `allow_sql_actions`,
`allow_cancel_actions`. `cli` is always display-only (the backend never executes it).

**Auth.** `config/auth.yaml` holds `users: {name: "sha256:<hex>"}`. Change the default
(`deploy/cloudrun.sh` refuses to deploy while it's still `changeme`):
```bash
python -c "import hashlib;print('sha256:'+hashlib.sha256(b'NEWPASS').hexdigest())"
```
On Cloud Run it's mounted from Secret Manager (rotate by updating the secret); it is **not**
baked into the image. Form auth is deliberately simple — for stronger access control front
the service with IAP. (The app also refuses to start until `admin_project` is configured —
no accidental queries against the placeholder project.)

**Identity (no key files):**

| Host | How it gets the dashboard SA | `BQO_SERVICE_ACCOUNT` |
|---|---|---|
| Cloud Run | `--service-account=<sa>` → ADC via metadata | empty |
| GCE VM | the VM's attached service account = the dashboard SA | empty |
| Non-GCP / local | base ADC **impersonates** the SA (needs `tokenCreator` on it) | `<sa email>` |

**Run on your own VM:**
```bash
cp .env.example .env          # set BQO_PROJECT etc.
$EDITOR config/auth.yaml      # change the default password
bash deploy/run-docker.sh --build
```

**Deploy to Cloud Run:**
```bash
DASHBOARD_SA=bqo-dashboard@$PROJECT.iam.gserviceaccount.com bash deploy/cloudrun.sh
```
Builds via Cloud Build → Artifact Registry and deploys with `--cpu=1 --memory=1Gi`,
WebSocket-friendly (`--session-affinity --timeout=3600 --min-instances=1`), and
`--allow-unauthenticated` (the form gates it). Verify the dashboard SA's roles first:
`BQO_DASHBOARD_SA=<sa> bash deploy/check_permissions.sh`. Remember to grant that SA
`dataEditor` on the **`obs` dataset** (not project-wide) — see §5.
