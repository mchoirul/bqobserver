# bq-observatory — ingestion & analytics spec

Everything runs on **BigQuery Scheduled Queries** (the DTS scheduler). No external
orchestrator. Three classes of job:

| Class | What | Cadence | Statefulness |
|---|---|---|---|
| Ingestion + merge | `INFORMATION_SCHEMA` → staging → curated `obs_*` | hourly | watermark + MERGE (idempotent) |
| Snapshot collection | storage & reservation state | daily / hourly | snapshot per day, MERGE on natural key |
| Rule evaluation | curated `obs_*` → `findings` | every 3h | reconciling MERGE (preserves dismissed) |

Analytical queries (§4) are **read-time**, not scheduled — they run on dashboard
load against the curated, partitioned tables and are parameterized by the filter bar.

Single region for now (`region` in settings). Within that region the framework
covers **multiple projects**, and the `scope` setting decides how it reads them:

- **`scope: organization`** — reads `JOBS_BY_ORGANIZATION` once (all projects in the
  org). Needs an org-level `bigquery.resourceViewer` grant. Collection SQL lives in
  `sql/collection/org/`.
- **`scope: project`** — when you lack org access. Loops the `projects` list and
  reads each project's `JOBS_BY_PROJECT` (qualified `` `proj`.`region`.… ``), needing
  only `resourceViewer` on each listed project. The loop unions all projects into the
  same staging, then one MERGE. Collection SQL lives in `sql/collection/project/`.

Scope-independent snapshots (reservations, assignments, commitments) live in
`sql/collection/common/` and are scheduled by `deploy.sh`. The **jobs / slots /
storage ingestion is a separate layer**: `deploy/ingest.sh <region>` reads the
region's entry in `config/ingestion.yaml` (its `scope` + `projects`), runs in that
region's location, and writes into the region-tagged store. Run it once per region;
`deploy/backfill.sh <region>` seeds history first. The watermark and MERGE are
**scoped to the region** (`WHERE region = '<region>'`), so a busy region can't
suppress a quiet one and re-collecting one region never touches another's rows.

### 1a. GCS as the middleman (standard ingestion path)

Ingestion routes through GCS: each region extracts to a stable, region-tagged path;
one loader consolidates into raw. This is the default for multi-region and gives a
replayable raw zone with a clean Extract/Load split.

```
extract.sh <region> --schedule   (hourly, in <region>)
   EXPORT DATA (parquet, trailing window) → gs://<bucket>/incoming/region=<r>/*.parquet   [OVERWRITE]
        (export bucket co-located with <region>; cross-region → Storage Transfer into hub_bucket)
load.sh --schedule               (hourly, in hub)
   LOAD DATA OVERWRITE incoming/** → staging → MERGE(job_id+region) → consolidated raw
```

Why this is simple to operate:

- **Stable overwrite path.** Each region overwrites `incoming/jobs/region=<r>/`, so
  the bucket holds exactly one current extract per region — no archiving, no manifest,
  no growth.

Naming convention (self-describing, stable):

```
gs://<bucket>/incoming/<entity>/region=<region>/<entity>__<region>__<NNNN>.parquet
   entity  = jobs | slot_timeline | storage     (one feed per entity)
   region= = Hive partition dir (prune by region); <region> also in the filename
   <NNNN>  = BigQuery export shard (fills the '*'); no timestamp → overwritable
```

The loader globs `gs://<hub_bucket>/incoming/jobs/*.parquet` (the `*` spans the
`region=…/` dir), so one load picks up every region's current `jobs` extract.
- **Self-correcting, order-independent.** The extract pulls a trailing window
  (`gcs.extract_lookback_hours`, default 4h, > schedule) and the load `MERGE` dedups,
  so extract and load can run in any order each hour; a late or skipped run heals on
  the next cycle. No DTS job-chaining needed.
- **Region-locality respected.** `EXPORT` and `LOAD` are co-location-bound; the only
  cross-region hop is a GCS object copy (Storage Transfer / `gcloud storage cp`),
  which is unrestricted. Same-location regions write straight to `hub_bucket`.
- **Typed.** PARQUET preserves `TIMESTAMP`/`DATE` across the round-trip.

The direct path (`ingest.sh <region>`, `INFORMATION_SCHEMA → MERGE`, no GCS) remains
as the simpler same-location alternative. Both share the staging schema and raw table.

---

## 1. Staging table schema

Staging is a transient landing zone, **truncated and rewritten every run**. It
mirrors the projected `JOBS` columns plus the region tag. No partitioning/clustering
— it only holds one incremental window. It is **region-local**: deploy renders
`{stg_dataset}` to `obs_stg_<r>` per region (single-region: plain `obs_stg`), so
concurrent per-region ingests never share a table and can't `TRUNCATE` each other.

```sql
CREATE TABLE IF NOT EXISTS `{admin_project}.{stg_dataset}.stg_jobs` (
  region                STRING,      -- literal per ingesting region, e.g. 'region-us'
  project_id            STRING,
  job_id                STRING,
  reservation_id        STRING,
  creation_date         DATE,
  creation_time         TIMESTAMP,
  start_time            TIMESTAMP,
  end_time              TIMESTAMP,
  job_duration_seconds  INT64,
  job_type              STRING,      -- QUERY | LOAD | EXTRACT | COPY
  statement_type        STRING,      -- SELECT | INSERT | MERGE | DDL ...
  user_email            STRING,
  state                 STRING,      -- always 'DONE' here
  error_reason          STRING,
  total_bytes_processed INT64,
  total_bytes_billed    INT64,
  total_slot_ms         INT64,
  est_on_demand_usd     FLOAT64,
  cache_hit             BOOL,
  has_where             BOOL,
  query                 STRING
);
```

The curated target `obs.jobs` has the **same columns**, partitioned by
`creation_date`, clustered by `project_id, user_email, reservation_id`, with a
396-day partition expiration. `region` makes the cluster/filter multi-region safe.

---

## 2. Ingestion & merge transform

One multi-statement scheduled query per region, **running in that region**. Step 0
`DECLARE`s the watermark once (so both window bounds agree), step 1 truncates the
region-local staging, step 2 extracts the watermark-bounded window, step 3 merges
into the region-local curated table. One script, no job chaining.

- **Watermark = `MAX(end_time)`** of the curated table (self-healing; a skipped run
  just resumes from where the table actually is). Declared once.
- **`state = 'DONE'` + watermark on `end_time`** avoids the long-running-job trap.
- **30-minute overlap** behind the watermark absorbs `INFORMATION_SCHEMA` latency.
- **2-day `creation_time` bound** keeps the metadata scan cheap (must exceed the
  longest-running job).
- **`MERGE` on `job_id + region`** = idempotent: dupes impossible, final state
  re-captured. The `INSERT` lists columns explicitly (not `INSERT ROW`) so a future
  schema change can't silently misalign staging and curated.

See `sql/collection/<scope>/jobs.sql` for the full script. Shape:

```sql
DECLARE watermark TIMESTAMP DEFAULT (
  SELECT COALESCE(MAX(end_time), TIMESTAMP '2000-01-01')
  FROM `{admin_project}.{obs_dataset}.jobs`);

TRUNCATE TABLE `{admin_project}.{stg_dataset}.stg_jobs`;

INSERT `{admin_project}.{stg_dataset}.stg_jobs` (region, project_id, job_id, ...)
SELECT '{region}', project_id, job_id, ...          -- projection from JOBS_BY_ORGANIZATION
FROM `{admin_project}.{region}.INFORMATION_SCHEMA.JOBS_BY_ORGANIZATION`
WHERE state = 'DONE'
  AND end_time      > TIMESTAMP_SUB(watermark, INTERVAL 30 MINUTE)
  AND creation_time > TIMESTAMP_SUB(watermark, INTERVAL 2 DAY);

MERGE `{admin_project}.{obs_dataset}.jobs` T
USING `{admin_project}.{stg_dataset}.stg_jobs` S
ON T.job_id = S.job_id AND T.region = S.region
WHEN NOT MATCHED THEN INSERT (region, project_id, job_id, ...) VALUES (S.region, S.project_id, ...)
WHEN MATCHED THEN UPDATE SET
  end_time = S.end_time, state = S.state, total_bytes_billed = S.total_bytes_billed,
  total_slot_ms = S.total_slot_ms, est_on_demand_usd = S.est_on_demand_usd;
```

**Multi-region consolidation.** Because the steps above run region-local, multi-region
deployments add a step: copy each `obs_<r>.jobs` into the hub `obs.jobs` (in
`hub_region`) via cross-region table copy (`bq cp` / Data Transfer cross-region copy)
or managed dataset replication — the physical copy crosses regions because SQL can't.
The dashboard reads only the hub. The same per-region-then-consolidate pattern
applies to `slot_timeline`, `storage_daily`, `reservation_state`, `assignment_state`,
and `commitment_daily`. Single-region deployments skip this entirely.

`slot_timeline` follows the same staging-optional pattern but recomputes a trailing
3-hour window (a recent hour's slot total is not final until its jobs finish) and
merges on `(period_hour, reservation_id)` with a `COALESCE` so on-demand's NULL
reservation does not slip the key. See `sql/collection/<scope>/slot_timeline.sql`.

Initial history: run `deploy/backfill.sh` (day-by-day MERGE over the 180-day
retention) **before** enabling the scheduler, so the watermark starts from real data.

---

## 3. Adopted Google SQL — staging compatibility

The ingestion projection in §2 **is** Google's `job_execution.sql` (Apache-2.0),
rewired to write staging instead of feeding a live dashboard. The other reports
become views/queries over the curated tables, not live `INFORMATION_SCHEMA`:

| Google report | Becomes | Reads |
|---|---|---|
| Job Execution | `sql/collection/<scope>/jobs.sql` | `JOBS_BY_ORGANIZATION` → `stg_jobs` → `obs.jobs` |
| Daily Utilization | `sql/views/v_daily_cost.sql` | `obs.jobs` |
| Hourly Utilization | `sql/views/v_slot_utilization_hourly.sql` | `obs.slot_timeline` |
| Reservation Utilization | `sql/queries/reservation_utilization.sql` (§4.6) | `obs.slot_timeline` + `obs.reservation_state` |
| Job Error | `sql/queries/query_errors.sql` (§4.7) | `obs.jobs` |
| Job Comparison | (future) query-regression rule | `obs.jobs` |

Compatibility rule: every column those reports reference exists in the staging /
curated schema above. Anything Google selects straight from `INFORMATION_SCHEMA`
that we do not persist (e.g. `job_stages`, `timeline` arrays) is summarized at
ingest into scalar columns (`total_slot_ms`, `job_duration_seconds`) so downstream
SQL never needs the live view again.

---

## 4. Analytical layer

All §4.1–4.7 queries share one filter contract so the dashboard's region / project /
interval controls bind uniformly. Empty array = "all", which supports single **and**
multi-select:

```sql
WHERE end_time >= @start_ts
  AND (ARRAY_LENGTH(@regions)  = 0 OR region     IN UNNEST(@regions))
  AND (ARRAY_LENGTH(@projects) = 0 OR project_id IN UNNEST(@projects))
```

`@start_ts` is derived in the app from the interval radio (`3h` / `6h` / `12h` / `1w`).
Each query is a file in `sql/queries/` that the app runs with bound parameters.

### 4.1 Top 10 slowest queries — `top_slow_queries.sql`
Rank `obs.jobs` (QUERY only) by `job_duration_seconds DESC`, LIMIT 10. Returns
user, statement_type, duration, slot_ms, bytes billed, est cost, query preview.

### 4.2 Top 10 active users — `top_active_users.sql`
`GROUP BY user_email`: job count, total slot-hours, total bytes billed, total est
cost. Ordered by job count (the "activity" measure), cost shown alongside.

### 4.3 Top 10 query slots — `top_slot_consumers.sql`
Top 10 QUERY jobs by `total_slot_ms` (slot-time = capacity pressure). This is the
"who is starving the reservation" view.

### 4.4 Top 10 query compute — `top_compute.sql`
Top 10 QUERY jobs by `total_bytes_processed` (data volume crunched = the on-demand
cost driver). Slots (4.3) and compute (4.4) intentionally differ: a query can be
slot-heavy but byte-light (complex joins on small data) or the reverse (a plain
scan of a huge table). Showing both is the core cost/performance tradeoff lens.

### 4.5 Storage insights — `storage_insights.sql`
Reads `obs.storage_daily` (daily snapshot of `TABLE_STORAGE`, see
`sql/collection/<scope>/storage_daily.sql`). Per project/dataset it breaks out:
- **logical**: `active_logical_bytes` (short-term) vs `long_term_logical_bytes`
- **physical**: `active_physical_bytes` + `long_term_physical_bytes` + `time_travel`
- **cost both ways**: logical-billing cost vs physical-billing cost, and a
  `cheaper_model` flag — the actionable best-practice signal (switch a dataset's
  billing model when physical compresses well below logical).

Short-term vs long-term: BigQuery drops storage to the long-term rate (~half) once
a table partition is unmodified for 90 days; the split shows how much you already
benefit and how much is still at the active rate.

### 4.6 Reservation utilization & type — `reservation_utilization.sql`
Joins `obs.slot_timeline` (used) to `obs.reservation_state` (capacity + edition +
autoscale max, snapshotted from `INFORMATION_SCHEMA.RESERVATIONS`). Per reservation:
mean/p95/peak slots used, baseline capacity, utilization %, **edition / type**
(Standard | Enterprise | Enterprise Plus, baseline vs autoscale), and the
on-demand-vs-reservation break-even (slot-hours × slot rate vs equivalent
bytes-billed × on-demand rate). Under-utilized baselines surface as idle-reservation
findings (§ rule pack).

### 4.7 Errors & query-type insights — `query_errors.sql`, `query_types.sql`
- Errors: `GROUP BY error_reason` over failed jobs (`state='DONE' AND error_reason
  IS NOT NULL`): count, distinct users affected, sample message, trend vs prior
  window.
- Query types: `GROUP BY job_type, statement_type`: count, slot-hours, est cost —
  shows whether SELECTs, DML, DDL, LOADs, or EXTRACTs dominate spend.

### 4.8 Landing page
A single scrollable pane (see `config/panels.yaml`):
1. Filter bar (§4.9) — sticky at top.
2. KPI row — spend today, slots in use vs capacity, on-demand MTD vs slot-equivalent,
   open findings.
3. Slot usage vs capacity (24h bars, autoscale spikes highlighted).
4. Two-up: Top slowest queries (4.1) · Top compute (4.4).
5. Two-up: Top active users (4.2) · Top slot consumers (4.3).
6. Reservation utilization (4.6) · Storage insights (4.5).
7. Errors & query types (4.7).
8. Findings & recommended actions (with inline remediation buttons).

Every panel below the filter bar is fed the same `@start_ts / @regions / @projects`,
so the whole page recomputes coherently when a filter changes.

### 4.9 Region / project filters
The filter bar offers an interval radio plus two multi-selects. Their option lists
come from `SELECT DISTINCT region` / `project_id FROM obs.jobs`. Selecting nothing
means "all" (empty array → the `ARRAY_LENGTH(...) = 0` branch). The app binds them
as `ArrayQueryParameter('regions','STRING',[...])` etc., so single or multiple
selection works with the same SQL.

---

## 5. Scheduling summary

| Scheduled query | Source | Schedule | Notes |
|---|---|---|---|
| `extract_<r>_<entity>` | per-region EXPORT to GCS (jobs/slot_timeline/storage) | every 3h (storage 24h) | overwrite stable path; org **or** project scope (`sql/export/{org,project}/`) |
| `load_<entity>_from_gcs` | GCS parquet → staging → MERGE (hub) | every 3h (storage 24h) | load `incoming/<entity>/*` |
| `collect_common_*` | `RESERVATIONS` / `ASSIGNMENTS` / `CAPACITY_COMMITMENTS` | every 3h | snapshot via `deploy.sh` |
| `eval_rules` | enabled `sql/rules/*` → `findings` (reconciling MERGE) | every 3h | new→open, gone→delete, dismissed kept |

Read-time (not scheduled): all of §4.1–4.7, run by the app with the filter params.
