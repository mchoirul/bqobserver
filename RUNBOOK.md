# bq-observatory — Operational Runbook

How bq-observatory actually runs in production: what's scheduled, who runs it, and the
operator lifecycle. For setup see [README](README.md); for engineering depth see
[SPEC](SPEC.md).

---

## 1. Two planes (the mental model)

bq-observatory has **two independent planes, and only one needs a host:**

| Plane | What it is | Where it runs | You host it? |
|---|---|---|---|
| **Data plane** — ingestion + detection | BigQuery **scheduled queries** | Google's BigQuery Data Transfer Service | **No** — serverless |
| **Dashboard** — the Streamlit UI | a long-running web process | a host you provide | **Yes** |

The "scheduler" is **not** something you install. There is no cron, VM, Airflow, or Cloud
Scheduler in the data plane — BigQuery runs the recurring queries for you. The only piece
that needs a home is the Streamlit dashboard (see §7).

---

## 2. What the scheduler is

Each recurring job is a **scheduled query** in the **BigQuery Data Transfer Service**,
registered by a `deploy/*.sh ... --schedule` call which runs:

```
bq mk --transfer_config --location=<loc> --service_account_name=<sa> \
  --data_source=scheduled_query --display_name=<name> --schedule=<cadence> \
  --params='{"query":"<the SQL>"}'
```

Once registered, **Google runs it on cadence — even with your laptop off.** The deploy
scripts only *create* these configs; they don't run a daemon. (Without `--schedule`, the
same scripts run the query once, immediately, for testing or backfill.)

---

## 3. What gets scheduled

| Created by | Display name | Runs in (location) | Cadence source |
|---|---|---|---|
| `deploy/deploy.sh` | `collect_common_<entity>` (reservation_state, assignment_state, commitment_daily) | admin region | `schedule` |
| `deploy/extract.sh <region> --schedule` | `extract_<region_short>_<entity>` (jobs / slot_timeline / storage → GCS) | **that region's location** | `schedules.<entity>` → else `schedule` |
| `deploy/load.sh --schedule` | `load_<entity>_from_gcs` (GCS → staging → MERGE) | **hub** (= admin region) | `schedules.<entity>` → else `schedule` |
| `deploy/ingest.sh <region> --schedule` | `ingest_<region_short>_<entity>` (direct, no GCS) | that region's location | `schedule` (no per-entity override) |
| `deploy/rules.sh --schedule` | `eval_rules` (reconciling MERGE into `findings`) | admin region | `schedules.rules` → else `schedule` |

`<region_short>` is the region with the `region-` prefix stripped (e.g. `region-us` → `us`),
which is also the BigQuery **location** the config runs in.

> **GCS path vs direct path** — choose one per region. The **GCS middleman** is
> `extract` (per region) + `load` (in the hub); the **direct** alternative is `ingest`
> (same-location only). Don't schedule both for the same region.

---

## 4. Cadence — where the timing comes from

All cadence lives in `config/settings.yaml`, nowhere else:

```yaml
schedule: "every 3 hours"     # default for everything
schedules:                    # optional per-feed overrides
  storage: "every 24 hours"   # honored by extract/load (storage entity)
  rules:   "every 6 hours"    # honored by eval_rules   (example)
```

- `extract` / `load` read a **per-entity** override (`schedules.<entity>`), falling back to
  `schedule`.
- `rules` reads `schedules.rules`, falling back to `schedule`.
- `ingest` and `collect_common_*` always use the default `schedule`.

Format is BigQuery's schedule syntax: `"every N hours"`, `"every day 06:00"`,
`"every monday 09:00"`, etc.

**To change cadence:** edit `settings.yaml`, then **re-run the same `--schedule` command**.
`bq mk --transfer_config` updates the existing config of that display name in place.

---

## 5. Execution identity

Scheduled queries are created with `--service_account_name=<service_account>` (the `SAP`
flag assembled in [`deploy/lib.sh`](deploy/lib.sh) from `settings.service_account`). So:

- **Google runs the recurring query as the service account** — not as you, and not tied to
  your session. The SA needs the data-plane roles (read `INFORMATION_SCHEMA`, write `obs_*`,
  etc.).
- **You** (the operator creating the schedule) need only `bigquery.transfers.update` to
  create it and `roles/iam.serviceAccountUser` on the SA to let it run as that SA.

See [README §5 "Permissions & IAM roles"](README.md#5-permissions--iam-roles) for the full
role matrix, and run `bash deploy/check_permissions.sh` to verify both principals.

> If `settings.service_account` is empty, scheduled queries run under the default Data
> Transfer behavior (your project's transfer identity) rather than a dedicated SA. Set a
> service account for production.

---

## 6. Operator lifecycle (run once, then it's managed)

```bash
./install.sh                                 # fill config, check IAM, set up .venv
bash deploy/deploy.sh                        # datasets, tables, views + collect_common_* schedules
bash deploy/backfill.sh <region>             # ONE-TIME history seed — runs immediately, NOT scheduled
                                             #   (loops day-by-day so the watermark starts from real data)

# Ingestion — pick ONE path per region:
bash deploy/extract.sh <region> --schedule   #   GCS path: per-region extract (runs in that region)
bash deploy/load.sh --schedule               #   GCS path: consolidate all regions (runs in hub)
#   ── or ──
bash deploy/ingest.sh <region> --schedule    #   direct path (same-location only)

bash deploy/rules.sh --schedule              # detection → findings
```

> **Run `backfill.sh` before you schedule ingestion.** On an empty table the watermark
> defaults to `2000-01-01`, so the *first* ingest scans the entire `INFORMATION_SCHEMA`
> retention window (~180 days) in one go. Backfilling first seeds the watermark from real
> data, so the scheduled runs only pull the recent delta — cheaper and faster.

After this, **steps above do not repeat.** BigQuery's Data Transfer Service drives ingestion
and detection on cadence. You return to the command line only to:

- change config (edit YAML → re-run the relevant `--schedule` command),
- add a region (`extract`/`ingest` + `backfill` for that region),
- or run the dashboard (§7).

Run `extract.sh`/`ingest.sh`/`backfill.sh` **once per region** listed in
`config/ingestion.yaml`.

---

## 7. Hosting the dashboard

The Streamlit app is the **only** component that is not serverless — it's a long-running web
server, not a scheduled job. Three ways to run it, all reading the curated `obs_*` tables and
writing remediations to `obs.action_log` as the **dashboard service account** (separate from
the scheduler SA):

```bash
# Local dev (your ADC):
.venv/bin/streamlit run app/streamlit_app.py

# Own VM (Docker — same image as Cloud Run):
cp .env.example .env && $EDITOR .env config/auth.yaml
bash deploy/run-docker.sh --build

# Cloud Run:
DASHBOARD_SA=bqo-dashboard@$PROJECT.iam.gserviceaccount.com bash deploy/cloudrun.sh
```

It is gated by **form auth** (`config/auth.yaml`) and takes actions (`sql` + `cancel`
in-app; `cli` display-only). Because it can act, **don't expose it unauthenticated** beyond
the form — prefer IAP/SSO/VPN. Full hosting/auth/identity detail and the dashboard SA's IAM:
[README §11](README.md#11-dashboard-hosting-vm-or-cloud-run) and
[§5](README.md#5-permissions--iam-roles). The **data plane above is unaffected** by where the
dashboard lives.

---

## 8. Monitoring & management

```bash
# List all scheduled queries in a location (region_short, e.g. "us"):
bq ls --transfer_config --transfer_location=<loc>

# Inspect one config (schedule, last run, next run, run-as SA):
bq show --transfer_config <resource-name>

# Force a run now (outside the schedule):
bq mk --transfer_run --run_time="$(date -u +%Y-%m-%dT%H:%M:%SZ)" <resource-name>

# Remove a schedule:
bq rm --transfer_config <resource-name>
```

- **Run history & failures:** BigQuery Console → *Scheduled queries* (filter by the display
  names in §3). Each run shows status, bytes processed, and errors.
- **Update a schedule or its SQL:** edit `config/*.yaml` / the `sql/` file, then re-run the
  originating `--schedule` command — it overwrites the existing config by display name.
- **Common failure causes:** the run-as SA missing a role (re-run
  `deploy/check_permissions.sh`), a region/location mismatch, or — on the GCS path across
  regions — the Storage Transfer job (§9) not yet set up.

---

## 9. Cross-region caveat (GCS path only)

For a region whose BigQuery **location differs from the hub**, the GCS hop is **not** a
scheduled query: `extract` writes parquet to a region-co-located bucket, and a **Storage
Transfer Service** job copies it to the hub bucket before `load` reads it. That transfer job
is **set up manually** (the deploy scripts do not create it). Same-location regions skip this
entirely — both `extract` and `load` are plain scheduled queries and need no transfer job.
See [SPEC §1a](SPEC.md) for the multi-region consolidation model.
