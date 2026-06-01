/* Rule: cold_table — large tables not modified in {unused_days} days. Reads the
 * consolidated snapshot (latest day) so the scheduled eval is cheap and region-wide.
 * Produces the findings schema. */
SELECT
  'cold_table'                                                  AS rule_id,
  'low'                                                         AS severity,
  CONCAT(project_id, '.', table_schema, '.', table_name)       AS target,
  'Large table, cold 90d+'                                     AS summary,
  CONCAT(ROUND(total_logical_bytes/POW(2,30)), ' GiB · modified ',
         FORMAT_DATE('%Y-%m-%d', DATE(storage_last_modified_time))) AS detail,
  DATE_DIFF(CURRENT_DATE(), DATE(storage_last_modified_time), DAY) AS observed,
  {unused_days}                                                AS threshold,
  (total_logical_bytes/POW(2,30)) * {active_storage_usd_per_gib_month} AS est_monthly_usd,
  CONCAT('ALTER TABLE `', table_schema, '.', table_name,
         '` SET OPTIONS (expiration_timestamp = TIMESTAMP_ADD(CURRENT_TIMESTAMP(), INTERVAL 30 DAY));')
                                                                AS remediation_sql,
  CAST(NULL AS STRING)                                          AS remediation_cli
FROM `{admin_project}.{obs_dataset}.storage_daily`
WHERE snapshot_date = (SELECT MAX(snapshot_date) FROM `{admin_project}.{obs_dataset}.storage_daily`)
  AND DATE_DIFF(CURRENT_DATE(), DATE(storage_last_modified_time), DAY) >= {unused_days}
  AND total_logical_bytes/POW(2,30) >= {min_gib}
