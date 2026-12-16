-- =====================================================================
-- Milestone 3 — Step 0: choose the gap threshold FROM THE DATA
-- Run this BEFORE 04_trajectories.sql and copy the numbers into the report.
--
-- Background: each tracker reports every ~5 s wall clock on average.
-- With speedFactor = 10 that is ~50 s of SIMULATED time between reports.
-- A "gap" is a time between two consecutive reports that is far above that
-- normal interval: the tracker went silent. Drawing a straight line across
-- it would invent movement that nobody observed.
-- =====================================================================

-- 1. Distribution of the time between consecutive reports (simulated seconds)
WITH gaps AS (
    SELECT EXTRACT(EPOCH FROM sim_ts - LAG(sim_ts) OVER w) AS gap_s
    FROM silver.position
    WINDOW w AS (PARTITION BY b_id, run_no ORDER BY sim_ts)
)
SELECT count(*)                                                    AS intervals,
       round(avg(gap_s)::numeric, 1)                               AS mean_s,
       round(percentile_cont(0.50) WITHIN GROUP (ORDER BY gap_s)::numeric, 1) AS p50_s,
       round(percentile_cont(0.90) WITHIN GROUP (ORDER BY gap_s)::numeric, 1) AS p90_s,
       round(percentile_cont(0.99) WITHIN GROUP (ORDER BY gap_s)::numeric, 1) AS p99_s,
       round(percentile_cont(0.999) WITHIN GROUP (ORDER BY gap_s)::numeric, 1) AS p999_s,
       round(max(gap_s)::numeric, 1)                               AS max_s
FROM gaps
WHERE gap_s IS NOT NULL;

-- 2. How many intervals (and buses) a candidate threshold would split
WITH gaps AS (
    SELECT b_id, run_no,
           EXTRACT(EPOCH FROM sim_ts - LAG(sim_ts) OVER w) AS gap_s
    FROM silver.position
    WINDOW w AS (PARTITION BY b_id, run_no ORDER BY sim_ts)
)
SELECT t.threshold_min,
       count(*) FILTER (WHERE g.gap_s > t.threshold_min * 60)                  AS splits,
       count(DISTINCT (g.b_id, g.run_no)) FILTER (WHERE g.gap_s > t.threshold_min * 60) AS bus_runs_split
FROM gaps g
CROSS JOIN (VALUES (2), (3), (5), (10), (15)) AS t(threshold_min)
WHERE g.gap_s IS NOT NULL
GROUP BY t.threshold_min
ORDER BY t.threshold_min;

-- 3. Histogram of intervals in 30-second buckets (for a chart in the report)
WITH gaps AS (
    SELECT EXTRACT(EPOCH FROM sim_ts - LAG(sim_ts) OVER w) AS gap_s
    FROM silver.position
    WINDOW w AS (PARTITION BY b_id, run_no ORDER BY sim_ts)
)
SELECT (floor(gap_s / 30) * 30)::int AS bucket_start_s,
       count(*)                      AS intervals
FROM gaps
WHERE gap_s IS NOT NULL AND gap_s < 1200
GROUP BY 1
ORDER BY 1;
