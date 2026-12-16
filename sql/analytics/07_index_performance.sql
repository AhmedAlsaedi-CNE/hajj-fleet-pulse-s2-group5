
-- Milestone 4: Index Performance Benchmark

CREATE SCHEMA IF NOT EXISTS analytics;

-- Create an isolated benchmark table without indexes
DROP TABLE IF EXISTS analytics.position_benchmark;

CREATE TABLE analytics.position_benchmark AS
SELECT * FROM silver.position;

ANALYZE analytics.position_benchmark;

-- Select a sample bus
SELECT b_id AS test_bus, run_no AS test_run
FROM analytics.position_benchmark
GROUP BY b_id, run_no
ORDER BY count(*) DESC
LIMIT 1 \gset

-- Select a sample gate
SELECT ST_AsText(key_point) AS gate
FROM mob.zone_area
WHERE role = 'entrance'
ORDER BY plan_id, zone_id
LIMIT 1 \gset

\timing on

-- ==========================================
-- PART A: BEFORE INDEXES
-- ==========================================

\echo 'Q1 BEFORE INDEX'

EXPLAIN (ANALYZE, BUFFERS)
SELECT *
FROM analytics.position_benchmark
WHERE b_id = :test_bus
AND run_no = :test_run;

\echo 'Q2 BEFORE INDEX'

EXPLAIN (ANALYZE, BUFFERS)
SELECT *
FROM analytics.position_benchmark
WHERE ST_DWithin(
    geom_utm,
    ST_GeomFromText(:'gate', 32637),
    200
);

\echo 'Q3 BEFORE INDEX'

EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*)
FROM analytics.position_benchmark
WHERE sp > 5;

-- ==========================================
-- PART B: CREATE INDEXES
-- ==========================================

CREATE INDEX idx_m4_bus_run
ON analytics.position_benchmark
(b_id, run_no, sim_ts);

CREATE INDEX idx_m4_geometry
ON analytics.position_benchmark
USING GIST (geom_utm);

CREATE INDEX idx_m4_speed
ON analytics.position_benchmark (sp);

ANALYZE analytics.position_benchmark;

-- ==========================================
-- PART C: AFTER INDEXES
-- ==========================================

\echo 'Q1 AFTER INDEX'

EXPLAIN (ANALYZE, BUFFERS)
SELECT *
FROM analytics.position_benchmark
WHERE b_id = :test_bus
AND run_no = :test_run;

\echo 'Q2 AFTER INDEX'

EXPLAIN (ANALYZE, BUFFERS)
SELECT *
FROM analytics.position_benchmark
WHERE ST_DWithin(
    geom_utm,
    ST_GeomFromText(:'gate', 32637),
    200
);

\echo 'Q3 AFTER INDEX'

EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*)
FROM analytics.position_benchmark
WHERE sp > 5;

-- ==========================================
-- PART D: INDEX SIZES
-- ==========================================

SELECT
    indexrelname AS index_name,
    pg_size_pretty(
        pg_relation_size(indexrelid)
    ) AS index_size
FROM pg_stat_user_indexes
WHERE schemaname = 'analytics'
AND relname = 'position_benchmark';

\timing off
