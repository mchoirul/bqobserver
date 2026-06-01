/*
 * Rule: no_partition_filter
 * Frequent, large scans whose query has no WHERE clause (proxy for a missing
 * partition/cluster filter). Emits one finding per (user, query shape).
 * Produces the findings schema. Parameters substituted from config/rules.yaml.
 */

SELECT
  'no_partition_filter'                                          AS rule_id,
  'high'                                                         AS severity,
  CONCAT(user_email, ' · ', SUBSTR(TO_HEX(MD5(query)), 1, 8))    AS target,
  'Frequent full scan with no filter'                           AS summary,
  CONCAT(COUNT(*), ' jobs/day · ',
         ROUND(AVG(total_bytes_billed)/POW(2,40), 2), ' TiB each') AS detail,
  AVG(total_bytes_billed)/POW(2,40)                              AS observed,
  {min_tib_scanned}                                             AS threshold,
  SUM(est_on_demand_usd) / COUNT(DISTINCT creation_date) * 30   AS est_monthly_usd,
  '-- Add a partition/cluster filter, e.g.:\n-- WHERE _PARTITIONDATE >= CURRENT_DATE() - 7'
                                                                AS remediation_sql,
  CAST(NULL AS STRING)                                          AS remediation_cli
FROM `{admin_project}.{obs_dataset}.jobs`
WHERE state = 'DONE'
  AND job_type = 'QUERY'
  AND NOT has_where
  AND total_bytes_billed/POW(2,40) >= {min_tib_scanned}
  AND creation_date >= CURRENT_DATE() - 7
GROUP BY user_email, query
HAVING COUNT(*) / 7 >= {min_jobs_per_day};
