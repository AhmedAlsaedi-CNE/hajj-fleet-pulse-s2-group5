
-- Milestone 4: Speed Analysis

CREATE SCHEMA IF NOT EXISTS analytics;

-- 1. Distance and average speed per bus run
CREATE OR REPLACE VIEW analytics.bus_speed AS
WITH metrics AS (
    SELECT
        r.b_id,
        r.run_no,
        bp.plan_id,
        r.n_points,
        startTimestamp(r.traj) AS start_ts,
        endTimestamp(r.traj) AS end_ts,
        length(r.traj) / 1000.0 AS distance_km,
        EXTRACT(EPOCH FROM duration(r.traj, TRUE))
            / 3600.0 AS duration_hours
    FROM mob.bus_run r
    LEFT JOIN ref.bus_plan_3nf bp
        ON bp.b_id = r.b_id
)
SELECT *,
    distance_km / NULLIF(duration_hours, 0)
        AS avg_speed_kmh
FROM metrics;

-- 2. Average speed per bus
SELECT
    b_id,
    ROUND(SUM(distance_km)::numeric, 2) AS total_km,
    ROUND(
        (SUM(distance_km) /
        NULLIF(SUM(duration_hours), 0))::numeric, 2
    ) AS avg_speed_kmh
FROM analytics.bus_speed
GROUP BY b_id
ORDER BY avg_speed_kmh NULLS LAST;

-- 3. Average speed per transport plan
CREATE OR REPLACE VIEW analytics.plan_speed AS
SELECT
    plan_id,
    COUNT(DISTINCT b_id) AS bus_count,
    SUM(distance_km) AS total_km,
    SUM(duration_hours) AS total_hours,
    SUM(distance_km) /
        NULLIF(SUM(duration_hours), 0)
        AS avg_speed_kmh
FROM analytics.bus_speed
WHERE plan_id IS NOT NULL
GROUP BY plan_id;

-- 4. Five slowest plans
SELECT
    plan_id,
    bus_count,
    ROUND(total_km::numeric, 2) AS total_km,
    ROUND(avg_speed_kmh::numeric, 2) AS avg_speed_kmh
FROM analytics.plan_speed
WHERE avg_speed_kmh IS NOT NULL
ORDER BY avg_speed_kmh ASC
LIMIT 5;

-- 5. Stop analysis for the five slowest plans
WITH slowest AS (
    SELECT plan_id, avg_speed_kmh
    FROM analytics.plan_speed
    WHERE avg_speed_kmh IS NOT NULL
    ORDER BY avg_speed_kmh
    LIMIT 5
)
SELECT
    s.plan_id,
    z.role,
    ROUND(s.avg_speed_kmh::numeric, 2)
        AS avg_speed_kmh,
    COUNT(*) FILTER (WHERE z.is_stop)
        AS stop_count,
    ROUND(
        (AVG(z.dwell_s) FILTER (WHERE z.is_stop)
        / 60.0)::numeric, 2
    ) AS avg_stop_minutes
FROM slowest s
JOIN mob.zone_visit z ON z.plan_id = s.plan_id
GROUP BY s.plan_id, z.role, s.avg_speed_kmh
ORDER BY s.avg_speed_kmh, avg_stop_minutes DESC;
