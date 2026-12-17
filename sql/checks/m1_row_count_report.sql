-- =====================================================================
-- Milestone 1 deliverable: row-count report and load audit
-- Read-only. Run after the ingester has captured the run.
--
-- Expected rate: each tracker reports every REPORT_MEAN_SEC seconds on
-- average (5 s by default, so activeBuses / 5 records per second, as in
-- the spec). The mean is read from /status (reporting.meanSec) so the
-- report is also right when the simulator runs with another setting.
--   expected per minute = activeBuses * 60 / meanSec   (= activeBuses * 12 at 5 s)
-- Minutes are counted on st (server send time, wall clock).
-- The first and last minute of the run are usually partial.
-- =====================================================================

-- 1. Records per minute vs expected
WITH per_minute AS (
    SELECT date_trunc('minute', to_timestamp(st / 1000.0)) AS minute,
           count(*)                                        AS records
    FROM raw.position
    WHERE st IS NOT NULL
    GROUP BY 1
),
status AS (
    SELECT polled_at,
           runs,
           active_buses,
           COALESCE((raw_status -> 'reporting' ->> 'meanSec')::numeric, 5) AS report_mean_sec
    FROM raw.sim_status
)
SELECT p.minute,
       s.runs                                                  AS run_no,
       s.active_buses,
       p.records,
       round(s.active_buses * 60 / s.report_mean_sec)          AS expected,
       round(100.0 * p.records
             / NULLIF(s.active_buses * 60 / s.report_mean_sec, 0), 1) AS pct_of_expected
FROM per_minute p
LEFT JOIN LATERAL (                 -- the /status poll closest to the middle of the minute
    SELECT * FROM status
    ORDER BY abs(EXTRACT(EPOCH FROM polled_at - (p.minute + interval '30 seconds')))
    LIMIT 1
) s ON true
ORDER BY p.minute;

-- 2. Summary over the full minutes where buses were active
WITH per_minute AS (
    SELECT date_trunc('minute', to_timestamp(st / 1000.0)) AS minute,
           count(*)                                        AS records
    FROM raw.position
    WHERE st IS NOT NULL
    GROUP BY 1
),
status AS (
    SELECT polled_at, active_buses,
           COALESCE((raw_status -> 'reporting' ->> 'meanSec')::numeric, 5) AS report_mean_sec
    FROM raw.sim_status
),
joined AS (
    SELECT p.minute, p.records,
           s.active_buses * 60 / s.report_mean_sec AS expected
    FROM per_minute p
    LEFT JOIN LATERAL (
        SELECT * FROM status
        ORDER BY abs(EXTRACT(EPOCH FROM polled_at - (p.minute + interval '30 seconds')))
        LIMIT 1
    ) s ON true
    WHERE p.minute > (SELECT min(minute) FROM per_minute)   -- drop partial first minute
      AND p.minute < (SELECT max(minute) FROM per_minute)   -- drop partial last minute
)
SELECT count(*)                                              AS full_minutes,
       sum(records)                                          AS records,
       round(sum(expected))                                  AS expected,
       round(100.0 * sum(records) / NULLIF(sum(expected), 0), 1) AS pct_of_expected,
       round(percentile_cont(0.5) WITHIN GROUP
             (ORDER BY 100.0 * records / NULLIF(expected, 0))::numeric, 1) AS median_pct_per_minute
FROM joined
WHERE expected > 0;

-- 3. Load audit: batches, rows, and whether every row is accounted for
SELECT count(*)                                         AS batches,
       sum(row_count)                                   AS rows_in_audit,
       (SELECT count(*) FROM raw.position)              AS rows_in_raw,
       round(avg(row_count))                            AS avg_rows_per_batch,
       max(row_count)                                   AS max_rows_per_batch,
       min(batch_time)                                  AS first_batch,
       max(batch_time)                                  AS last_batch,
       to_timestamp(min(first_st) / 1000.0)             AS first_record_st,
       to_timestamp(max(last_st)  / 1000.0)             AS last_record_st
FROM raw.load_audit;

-- 4. Ingestion outages: gaps between consecutive batches longer than 10 s
--    (the ingester writes every ~2 s while data flows; long gaps at the very
--    end are normal when the run is over)
SELECT prev_batch_time,
       batch_time,
       round(EXTRACT(EPOCH FROM batch_time - prev_batch_time)) AS gap_s
FROM (
    SELECT batch_time,
           LAG(batch_time) OVER (ORDER BY batch_time) AS prev_batch_time
    FROM raw.load_audit
) t
WHERE batch_time - prev_batch_time > interval '10 seconds'
ORDER BY gap_s DESC
LIMIT 20;

-- 5. Runs seen by the /status poller (needed for run_no and sim_ts)
SELECT runs                         AS run_no,
       window_start,
       speed_factor,
       min(polled_at)               AS first_poll,
       max(polled_at)               AS last_poll,
       count(*)                     AS polls,
       bool_or(finished)            AS finished_seen
FROM raw.sim_status
GROUP BY runs, window_start, speed_factor
ORDER BY first_poll;
