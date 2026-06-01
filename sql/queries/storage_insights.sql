-- 4.5 Storage insights: logical vs physical, short-term (active) vs long-term,
-- and which billing model is cheaper per dataset. Reads the daily snapshot
-- (latest day) so it is cheap and history-aware.
WITH latest AS (
  SELECT * FROM `{admin_project}.{obs_dataset}.storage_daily`
  WHERE snapshot_date = (SELECT MAX(snapshot_date) FROM `{admin_project}.{obs_dataset}.storage_daily`)
    AND (ARRAY_LENGTH(@regions)  = 0 OR region     IN UNNEST(@regions))
    AND (ARRAY_LENGTH(@projects) = 0 OR project_id IN UNNEST(@projects))
)
SELECT
  region, project_id, table_schema AS dataset,
  ROUND(SUM(active_logical_bytes)   /POW(2,30), 1) AS short_term_logical_gib,
  ROUND(SUM(long_term_logical_bytes)/POW(2,30), 1) AS long_term_logical_gib,
  ROUND(SUM(total_physical_bytes)   /POW(2,30), 1) AS physical_gib,
  -- logical billing model cost
  ROUND(SUM(active_logical_bytes)/POW(2,30)    * {active_storage_usd_per_gib_month}
      + SUM(long_term_logical_bytes)/POW(2,30) * {long_term_storage_usd_per_gib_month}, 2) AS logical_usd_mo,
  -- physical billing model cost (rates from settings.yaml pricing; include time travel + fail-safe)
  ROUND(SUM(active_physical_bytes)/POW(2,30)    * {active_physical_usd_per_gib_month}
      + SUM(long_term_physical_bytes)/POW(2,30) * {long_term_physical_usd_per_gib_month}, 2) AS physical_usd_mo,
  IF(
    SUM(active_physical_bytes)/POW(2,30) * {active_physical_usd_per_gib_month}
    + SUM(long_term_physical_bytes)/POW(2,30) * {long_term_physical_usd_per_gib_month}
    < SUM(active_logical_bytes)/POW(2,30) * {active_storage_usd_per_gib_month}
    + SUM(long_term_logical_bytes)/POW(2,30) * {long_term_storage_usd_per_gib_month},
    'physical', 'logical') AS cheaper_model
FROM latest
GROUP BY region, project_id, dataset
ORDER BY logical_usd_mo DESC
LIMIT 50;
