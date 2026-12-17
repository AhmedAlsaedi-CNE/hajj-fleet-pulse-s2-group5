
-- Milestone 4 - Question 2: Index Performance
-- PostgreSQL / PostGIS
-- One warm-up and five measured executions per query.

\set ON_ERROR_STOP on
\pset pager off
\timing on

-- Inspect existing indexes.
\di silver.*

BEGIN;

-- Prevent concurrent changes during benchmarking.
LOCK TABLE silver.position IN ACCESS EXCLUSIVE MODE;

-- Temporarily remove competing indexes.
-- ROLLBACK restores all original indexes.

DROP INDEX IF EXISTS silver.idx_silver_position_bus_run_ts;
DROP INDEX IF EXISTS silver.uq_silver_position_b_id_run_sim_ts;
DROP INDEX IF EXISTS silver.idx_silver_position_geom;
DROP INDEX IF EXISTS silver.idx_silver_position_geom_utm;

ANALYZE silver.position;

-- Store benchmark queries.
CREATE TEMP TABLE m4_queries (
    query_id text PRIMARY KEY,
    query_text text NOT NULL
);

-- Store execution results.
CREATE TEMP TABLE m4_results (
    phase text,
    query_id text,
    attempt integer,
    execution_ms double precision,
    shared_hit_blocks bigint,
    shared_read_blocks bigint,
    execution_plan jsonb
);

-- Store index creation costs.
CREATE TEMP TABLE m4_index_cost (
    index_name text,
    creation_ms double precision,
    size_bytes bigint
);

-- Q1: Reports of one bus in one run, in time order.
INSERT INTO m4_queries
SELECT
    'Q1',
    format(
        'SELECT * FROM silver.position
         WHERE b_id = %L AND run_no = %L
         ORDER BY sim_ts',
        b_id, run_no
    )
FROM silver.position
GROUP BY b_id, run_no
ORDER BY count(*) DESC, b_id, run_no
LIMIT 1;

-- Q2: Bus reports within 200 meters of an entrance.
INSERT INTO m4_queries
SELECT
    'Q2',
    format(
        'SELECT * FROM silver.position
         WHERE ST_DWithin(
             ST_Transform(geom, 32637),
             ST_GeomFromText(%L, 32637),
             200
         )',
        ST_AsText(key_point)
    )
FROM mob.zone_area
WHERE role = 'entrance'
ORDER BY plan_id, zone_id
LIMIT 1;

-- Q3: Number of reports per bus above 5 km/h.
INSERT INTO m4_queries VALUES (
    'Q3',
    'SELECT b_id, count(*) AS report_count
     FROM silver.position
     WHERE sp > 5
     GROUP BY b_id'
);

SELECT * FROM m4_queries ORDER BY query_id;

-- Benchmark function.
-- Attempt 0 is warm-up and is excluded from results.
CREATE FUNCTION pg_temp.m4_benchmark(p_phase text)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
    q record;
    i integer;
    p jsonb;
BEGIN
    IF (SELECT count(*) FROM m4_queries) <> 3 THEN
        RAISE EXCEPTION 'Expected three benchmark queries';
    END IF;

    FOR q IN
        SELECT * FROM m4_queries ORDER BY query_id
    LOOP
        FOR i IN 0..5 LOOP

            EXECUTE
                'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) '
                || q.query_text
            INTO p;

            IF i > 0 THEN
                INSERT INTO m4_results VALUES (
                    p_phase,
                    q.query_id,
                    i,
                    (p->0->>'Execution Time')::double precision,
                    COALESCE(
                        (p->0->'Plan'->>'Shared Hit Blocks')::bigint,
                        0
                    ),
                    COALESCE(
                        (p->0->'Plan'->>'Shared Read Blocks')::bigint,
                        0
                    ),
                    p
                );
            END IF;
        END LOOP;
    END LOOP;
END;
$$;

-- ==========================================
-- PART A: BEFORE INDEXES
-- ==========================================

\echo 'BENCHMARK BEFORE INDEXES'

SELECT pg_temp.m4_benchmark('before');

-- ==========================================
-- PART B: BUILD INDEXES AND MEASURE COST
-- ==========================================

DO $$
DECLARE
    idx record;
    started_at timestamptz;
    elapsed_ms double precision;
BEGIN
    FOR idx IN
        SELECT * FROM (
            VALUES
            (
                'idx_m4_bus_run',
                'CREATE INDEX idx_m4_bus_run
                 ON silver.position (b_id, run_no, sim_ts)'
            ),
            (
                'idx_m4_geometry',
                'CREATE INDEX idx_m4_geometry
                 ON silver.position
                 USING GIST (ST_Transform(geom, 32637))'
            ),
            (
                'idx_m4_speed',
                'CREATE INDEX idx_m4_speed
                 ON silver.position (sp)'
            )
        ) AS indexes(index_name, ddl)
    LOOP
        started_at := clock_timestamp();

        EXECUTE idx.ddl;

        elapsed_ms :=
            EXTRACT(EPOCH FROM
                clock_timestamp() - started_at
            ) * 1000;

        INSERT INTO m4_index_cost VALUES (
            idx.index_name,
            elapsed_ms,
            pg_relation_size(
                format('silver.%I', idx.index_name)::regclass
            )
        );
    END LOOP;
END;
$$;

ANALYZE silver.position;

-- ==========================================
-- PART C: AFTER INDEXES
-- ==========================================

\echo 'BENCHMARK AFTER INDEXES'

SELECT pg_temp.m4_benchmark('after');

-- ==========================================
-- PART D: INDIVIDUAL MEASUREMENTS
-- ==========================================

SELECT
    query_id,
    phase,
    attempt,
    round(execution_ms::numeric, 3) AS execution_ms,
    shared_hit_blocks,
    shared_read_blocks
FROM m4_results
ORDER BY query_id, phase DESC, attempt;

-- ==========================================
-- PART E: MEDIAN OF FIVE RUNS
-- ==========================================

WITH medians AS (
    SELECT
        query_id,
        phase,
        count(*) AS measured_runs,
        percentile_cont(0.5)
            WITHIN GROUP (ORDER BY execution_ms) AS median_ms
    FROM m4_results
    GROUP BY query_id, phase
)
SELECT
    b.query_id,
    b.measured_runs AS before_runs,
    a.measured_runs AS after_runs,
    round(b.median_ms::numeric, 3) AS before_ms,
    round(a.median_ms::numeric, 3) AS after_ms,
    round(
        (100 * (b.median_ms - a.median_ms) /
        NULLIF(b.median_ms, 0))::numeric, 2
    ) AS reduction_pct,
    round(
        (b.median_ms /
        NULLIF(a.median_ms, 0))::numeric, 2
    ) AS speedup
FROM medians b
JOIN medians a USING (query_id)
WHERE b.phase = 'before'
AND a.phase = 'after'
ORDER BY b.query_id;

-- ==========================================
-- PART F: MEDIAN BUFFER USAGE
-- ==========================================

SELECT
    query_id,
    phase,
    percentile_cont(0.5) WITHIN GROUP (
        ORDER BY shared_hit_blocks
    ) AS median_shared_hits,
    percentile_cont(0.5) WITHIN GROUP (
        ORDER BY shared_read_blocks
    ) AS median_shared_reads
FROM m4_results
GROUP BY query_id, phase
ORDER BY query_id, phase DESC;

-- ==========================================
-- PART G: INDEX CREATION COSTS
-- ==========================================

SELECT
    index_name,
    round(creation_ms::numeric, 3) AS creation_ms,
    size_bytes,
    pg_size_pretty(size_bytes) AS index_size
FROM m4_index_cost
ORDER BY index_name;

-- Q3 selectivity.
SELECT
    count(*) AS total_reports,
    count(*) FILTER (WHERE sp > 5) AS matching_reports,
    round(
        100.0 * count(*) FILTER (WHERE sp > 5) /
        NULLIF(count(*), 0), 2
    ) AS matching_pct
FROM silver.position;

-- Print full execution plans for all measured runs.
SELECT
    query_id,
    phase,
    attempt,
    jsonb_pretty(execution_plan) AS execution_plan
FROM m4_results
ORDER BY query_id, phase DESC, attempt;

-- Restore original indexes and remove benchmark changes.
ROLLBACK;

\echo 'ORIGINAL INDEXES RESTORED'
\di silver.*

\timing off

-- Milestone 4 - Question 2: Index Performance
-- PostgreSQL / PostGIS
-- One warm-up and five measured executions per query.

\set ON_ERROR_STOP on
\pset pager off
\timing on

-- Inspect existing indexes.
\di silver.*

BEGIN;

-- Prevent concurrent changes during benchmarking.
LOCK TABLE silver.position IN ACCESS EXCLUSIVE MODE;

-- Temporarily remove competing indexes.
-- ROLLBACK restores all original indexes.

DROP INDEX IF EXISTS silver.idx_silver_position_bus_run_ts;
DROP INDEX IF EXISTS silver.uq_silver_position_b_id_run_sim_ts;
DROP INDEX IF EXISTS silver.idx_silver_position_geom;
DROP INDEX IF EXISTS silver.idx_silver_position_geom_utm;

ANALYZE silver.position;

-- Store benchmark queries.
CREATE TEMP TABLE m4_queries (
    query_id text PRIMARY KEY,
    query_text text NOT NULL
);

-- Store execution results.
CREATE TEMP TABLE m4_results (
    phase text,
    query_id text,
    attempt integer,
    execution_ms double precision,
    shared_hit_blocks bigint,
    shared_read_blocks bigint,
    execution_plan jsonb
);

-- Store index creation costs.
CREATE TEMP TABLE m4_index_cost (
    index_name text,
    creation_ms double precision,
    size_bytes bigint
);

-- Q1: Reports of one bus in one run, in time order.
INSERT INTO m4_queries
SELECT
    'Q1',
    format(
        'SELECT * FROM silver.position
         WHERE b_id = %L AND run_no = %L
         ORDER BY sim_ts',
        b_id, run_no
    )
FROM silver.position
GROUP BY b_id, run_no
ORDER BY count(*) DESC, b_id, run_no
LIMIT 1;

-- Q2: Bus reports within 200 meters of an entrance.
INSERT INTO m4_queries
SELECT
    'Q2',
    format(
        'SELECT * FROM silver.position
         WHERE ST_DWithin(
             ST_Transform(geom, 32637),
             ST_GeomFromText(%L, 32637),
             200
         )',
        ST_AsText(key_point)
    )
FROM mob.zone_area
WHERE role = 'entrance'
ORDER BY plan_id, zone_id
LIMIT 1;

-- Q3: Number of reports per bus above 5 km/h.
INSERT INTO m4_queries VALUES (
    'Q3',
    'SELECT b_id, count(*) AS report_count
     FROM silver.position
     WHERE sp > 5
     GROUP BY b_id'
);

SELECT * FROM m4_queries ORDER BY query_id;

-- Benchmark function.
-- Attempt 0 is warm-up and is excluded from results.
CREATE FUNCTION pg_temp.m4_benchmark(p_phase text)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
    q record;
    i integer;
    p jsonb;
BEGIN
    IF (SELECT count(*) FROM m4_queries) <> 3 THEN
        RAISE EXCEPTION 'Expected three benchmark queries';
    END IF;

    FOR q IN
        SELECT * FROM m4_queries ORDER BY query_id
    LOOP
        FOR i IN 0..5 LOOP

            EXECUTE
                'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) '
                || q.query_text
            INTO p;

            IF i > 0 THEN
                INSERT INTO m4_results VALUES (
                    p_phase,
                    q.query_id,
                    i,
                    (p->0->>'Execution Time')::double precision,
                    COALESCE(
                        (p->0->'Plan'->>'Shared Hit Blocks')::bigint,
                        0
                    ),
                    COALESCE(
                        (p->0->'Plan'->>'Shared Read Blocks')::bigint,
                        0
                    ),
                    p
                );
            END IF;
        END LOOP;
    END LOOP;
END;
$$;

-- ==========================================
-- PART A: BEFORE INDEXES
-- ==========================================

\echo 'BENCHMARK BEFORE INDEXES'

SELECT pg_temp.m4_benchmark('before');

-- ==========================================
-- PART B: BUILD INDEXES AND MEASURE COST
-- ==========================================

DO $$
DECLARE
    idx record;
    started_at timestamptz;
    elapsed_ms double precision;
BEGIN
    FOR idx IN
        SELECT * FROM (
            VALUES
            (
                'idx_m4_bus_run',
                'CREATE INDEX idx_m4_bus_run
                 ON silver.position (b_id, run_no, sim_ts)'
            ),
            (
                'idx_m4_geometry',
                'CREATE INDEX idx_m4_geometry
                 ON silver.position
                 USING GIST (ST_Transform(geom, 32637))'
            ),
            (
                'idx_m4_speed',
                'CREATE INDEX idx_m4_speed
                 ON silver.position (sp)'
            )
        ) AS indexes(index_name, ddl)
    LOOP
        started_at := clock_timestamp();

        EXECUTE idx.ddl;

        elapsed_ms :=
            EXTRACT(EPOCH FROM
                clock_timestamp() - started_at
            ) * 1000;

        INSERT INTO m4_index_cost VALUES (
            idx.index_name,
            elapsed_ms,
            pg_relation_size(
                format('silver.%I', idx.index_name)::regclass
            )
        );
    END LOOP;
END;
$$;

ANALYZE silver.position;

-- ==========================================
-- PART C: AFTER INDEXES
-- ==========================================

\echo 'BENCHMARK AFTER INDEXES'

SELECT pg_temp.m4_benchmark('after');

-- ==========================================
-- PART D: INDIVIDUAL MEASUREMENTS
-- ==========================================

SELECT
    query_id,
    phase,
    attempt,
    round(execution_ms::numeric, 3) AS execution_ms,
    shared_hit_blocks,
    shared_read_blocks
FROM m4_results
ORDER BY query_id, phase DESC, attempt;

-- ==========================================
-- PART E: MEDIAN OF FIVE RUNS
-- ==========================================

WITH medians AS (
    SELECT
        query_id,
        phase,
        count(*) AS measured_runs,
        percentile_cont(0.5)
            WITHIN GROUP (ORDER BY execution_ms) AS median_ms
    FROM m4_results
    GROUP BY query_id, phase
)
SELECT
    b.query_id,
    b.measured_runs AS before_runs,
    a.measured_runs AS after_runs,
    round(b.median_ms::numeric, 3) AS before_ms,
    round(a.median_ms::numeric, 3) AS after_ms,
    round(
        (100 * (b.median_ms - a.median_ms) /
        NULLIF(b.median_ms, 0))::numeric, 2
    ) AS reduction_pct,
    round(
        (b.median_ms /
        NULLIF(a.median_ms, 0))::numeric, 2
    ) AS speedup
FROM medians b
JOIN medians a USING (query_id)
WHERE b.phase = 'before'
AND a.phase = 'after'
ORDER BY b.query_id;

-- ==========================================
-- PART F: MEDIAN BUFFER USAGE
-- ==========================================

SELECT
    query_id,
    phase,
    percentile_cont(0.5) WITHIN GROUP (
        ORDER BY shared_hit_blocks
    ) AS median_shared_hits,
    percentile_cont(0.5) WITHIN GROUP (
        ORDER BY shared_read_blocks
    ) AS median_shared_reads
FROM m4_results
GROUP BY query_id, phase
ORDER BY query_id, phase DESC;

-- ==========================================
-- PART G: INDEX CREATION COSTS
-- ==========================================

SELECT
    index_name,
    round(creation_ms::numeric, 3) AS creation_ms,
    size_bytes,
    pg_size_pretty(size_bytes) AS index_size
FROM m4_index_cost
ORDER BY index_name;

-- Q3 selectivity.
SELECT
    count(*) AS total_reports,
    count(*) FILTER (WHERE sp > 5) AS matching_reports,
    round(
        100.0 * count(*) FILTER (WHERE sp > 5) /
        NULLIF(count(*), 0), 2
    ) AS matching_pct
FROM silver.position;

-- Print full execution plans for all measured runs.
SELECT
    query_id,
    phase,
    attempt,
    jsonb_pretty(execution_plan) AS execution_plan
FROM m4_results
ORDER BY query_id, phase DESC, attempt;

-- Restore original indexes and remove benchmark changes.
ROLLBACK;

\echo 'ORIGINAL INDEXES RESTORED'
\di silver.*

\timing off
