-- =====================================================================
-- Milestone 3 — Part 1: one MobilityDB trajectory per bus per run
-- Input : silver.position (b_id, run_no, sim_ts, geom_utm)
--         geom_utm is already EPSG:32637 (UTM zone 37N, meters), so the
--         trajectory is metric without a transform() call.
--         The unique index (b_id, run_no, sim_ts) on silver.position
--         guarantees strictly increasing timestamps per bus and run,
--         which MobilityDB requires.
-- Output: mob.bus_run (b_id, run_no, traj, ...)
--
-- Gap handling: tgeompointSeqSetGaps splits the trajectory into separate
-- sequences wherever two consecutive reports are more than GAP apart.
-- Inside a gap there is no position, so no straight line is drawn across it,
-- no distance is counted and no zone "visit" is invented.
--
-- GAP = 10 minutes of simulated time. Justification (m3_00_gap_analysis.sql
-- run on data with the course fault profile, speedFactor 30):
--   * normal reporting: mean 64 s, p99 180 s, p999 240 s, longest normal
--     interval 360 s (6 min). These come from the random (Poisson) report
--     timing, not from outages.
--   * the simulator's injected tracker dropouts last 2 min of wall clock,
--     i.e. 60 min simulated at speedFactor 30 (20 min at speedFactor 10).
--     7 dropouts happened while a bus was moving; they show as gaps of
--     3630-3720 s. The other dropouts fell before departure or after the
--     trip, when the bus was not reporting anyway.
--   * 5 min would also split 9 normal intervals of 300-360 s (false splits);
--     10 min splits exactly the 7 injected dropouts and nothing else.
--   * 10 min stays above the normal tail and below the shortest dropout at
--     both speedFactor 10 and 30.
-- =====================================================================

CREATE SCHEMA IF NOT EXISTS mob;

DROP TABLE IF EXISTS mob.bus_run CASCADE;

CREATE TABLE mob.bus_run AS
SELECT b_id,
       run_no,
       tgeompointSeqSetGaps(
           array_agg(tgeompoint(geom_utm, sim_ts) ORDER BY sim_ts),
           interval '10 minutes'                -- GAP threshold (simulated time)
       )                                        AS traj,
       count(*)                                 AS n_points
FROM silver.position
GROUP BY b_id, run_no;

ALTER TABLE mob.bus_run ADD PRIMARY KEY (b_id, run_no);
CREATE INDEX idx_bus_run_traj ON mob.bus_run USING gist (traj);
ANALYZE mob.bus_run;

-- ---------------------------------------------------------------------
-- Checks (copy results into the report)
-- ---------------------------------------------------------------------

-- 1. One row per bus per run, SRID 32637, and how many pieces the gaps made
SELECT count(*)                                    AS bus_runs,
       count(DISTINCT b_id)                        AS buses,
       min(SRID(traj))                             AS srid_min,
       max(SRID(traj))                             AS srid_max,
       sum(numSequences(traj))                     AS total_sequences,
       count(*) FILTER (WHERE numSequences(traj) > 1) AS bus_runs_with_gaps,
       max(numSequences(traj))                     AS max_sequences
FROM mob.bus_run;

-- 2. Every bus in silver has a trajectory (expect 0 rows)
SELECT DISTINCT p.b_id, p.run_no
FROM silver.position p
LEFT JOIN mob.bus_run r USING (b_id, run_no)
WHERE r.b_id IS NULL;

-- 3. Effect of splitting at gaps: distance with vs without the straight
--    lines across the gaps (the difference is "invented" distance)
WITH no_gaps AS (
    SELECT b_id, run_no,
           tgeompointSeq(array_agg(tgeompoint(geom_utm, sim_ts) ORDER BY sim_ts)) AS traj
    FROM silver.position
    GROUP BY b_id, run_no
)
SELECT round((sum(length(n.traj)) / 1000)::numeric, 1)                       AS km_one_sequence,
       round((sum(length(r.traj)) / 1000)::numeric, 1)                       AS km_split_at_gaps,
       round((sum(length(n.traj) - length(r.traj)) / 1000)::numeric, 1)     AS km_across_gaps
FROM no_gaps n
JOIN mob.bus_run r USING (b_id, run_no);

-- 4. One sample trajectory, readable
SELECT b_id, run_no, n_points,
       startTimestamp(traj)                    AS first_ts,
       endTimestamp(traj)                      AS last_ts,
       numSequences(traj)                      AS sequences,
       round((length(traj) / 1000)::numeric, 2) AS km
FROM mob.bus_run
ORDER BY n_points DESC
LIMIT 5;
