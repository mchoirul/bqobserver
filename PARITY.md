# Parity with Google's system_tables dashboard

Every chart in Google's six Looker Studio reports is reproduced here as a page in
the Streamlit app (sidebar), **plus** the extra ★ Highlight overview page on top.
Source: `GoogleCloudPlatform/bigquery-utils/dashboards/system_tables`.

| Google report → chart | Here (page / panel) | Query |
|---|---|---|
| **Daily Utilization** scorecards (projects/reservations/users) | Daily Utilization / scorecards | `daily_scorecards.sql` |
| Daily — overall slot-days | Daily / Overall | `daily_overall.sql` |
| Daily — by job type / project / reservation / user | Daily / By {dimension} (selector) | `daily_by_dimension.sql` |
| Daily — by top usage | Daily / Top usage days | `daily_top.sql` |
| **Hourly Utilization** overall slot-hours (+trend) | Hourly / Overall | `hourly_overall.sql` |
| Hourly — by job type / project / reservation / user | Hourly / By {dimension} (selector) | `hourly_by_dimension.sql` |
| Hourly — heatmap (day × hour) | Hourly / Heatmap | `hourly_heatmap.sql` |
| **Reservation Utilization** — current assignments | Reservation / Current assignments | `current_assignments.sql` |
| Reservation — utilization 7d & 30d (avg util/capacity) | Reservation / Utilization (interval = 1w/30d) | `reservation_utilization.sql` |
| Reservation — commitments timeline | Reservation / Commitments timeline | `commitments_timeline.sql` |
| **Job Execution** scorecards (job counts, avg slots, TB, duration, by state) | Job Execution / scorecards | `job_execution_scorecards.sql` |
| Job Execution — per-job table | Job Execution / table | `job_execution_table.sql` |
| **Job Error** scorecards (count, % errored) | Job Errors / scorecards | `error_scorecards.sql` |
| Job Error — by project (pie) | Job Errors / by project | `errors_by_project.sql` |
| Job Error — by reason (pie) | Job Errors / by reason | `query_errors.sql` |
| Job Error — by project/type/statement/reason table | Job Errors / multi-dim table | `errors_by_dimensions.sql` |
| **Job Comparison** — side-by-side stats | Job Comparison / side-by-side | `job_comparison_stats.sql` |
| Job Comparison — job analyzer (stages % of time) | Job Comparison / stages | `job_analyzer.sql` |
| Job Comparison — concurrency (jobs in same project) | Job Comparison / concurrency | `job_concurrency.sql` |

## Deltas vs. Google (intentional)

**Added, not in Google:** ★ Highlight overview page, Top-N queries (slow / compute /
slots / users), query-type spend breakdown, **storage insights** (logical vs
physical, short vs long-term, cheaper-model flag), and the whole **findings +
one-click remediation + action log** layer. Google's dashboard is read-only and
has no storage or action surface.

**Fidelity notes:**
- Daily utilization is computed from `obs.jobs` aggregated by day — identical to
  Google's method (`total_slot_ms` ÷ ms/day).
- Hourly *overall* on the Highlight page uses the accurate per-hour
  `obs.slot_timeline`; the Hourly page's *breakdowns* attribute each job's
  `total_slot_ms` to its `end_time` hour (a per-job approximation, since
  `slot_timeline` is not dimensioned by project/user). Acceptable for trend shape;
  use the comparison page for exact per-job accounting.
- Job Comparison's concurrency mirrors Google's "active jobs in same project" and
  stage analyzer; Google additionally has a per-minute concurrency time series and
  an org-wide slot-capacity overlay — straightforward to add as extra panels using
  the same two-job query pattern.
- Filters: Google filters per-report (date/project/reservation/job_type/user). Here
  the shared bar covers interval + region + project globally; reservation/job_type/
  user narrowing is available via the by-dimension selector and the table columns.
