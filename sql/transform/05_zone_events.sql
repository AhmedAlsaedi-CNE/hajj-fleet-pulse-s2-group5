-- =====================================================================
-- Milestone 3 — Part 2: zone events (enter, exit, dwell)
-- Input : mob.bus_run (b_id, run_no, traj)        -- 04_trajectories.sql
--         ref.bus_plan_3nf (b_id, plan_id)
--         ref.plan_zone (plan_id, zone_id, role)  -- shared, deduplicated zones
--         ref.zone (zone_id, geom_utm)
--         ref.plans (entrance_point_geom)         -- gate key point
-- Output: mob.zone_area        detection area per plan and role
--         mob.zone_visit_raw   every period inside an area (straight from MobilityDB)
--         mob.zone_visit       periods merged into visits, flagged stop / pass-through
--         mob.bus_zone_summary EVERY bus of the plans (2,090), main visit per role
--         mob.bus_trip_status  one row per bus: no data / never left / complete ...
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Zone areas used for detection
--    Buses stop at the plan's KEY POINTS:
--      pickup          -> the pickup point itself
--      entrance        -> the gate point (entrance_point_geom)
--      dropoff         -> the middle of the drop-off area
--      get/set_parking -> the middle of the parking area
--    Some key points lie a little outside their polygon, so each area is
--      the zone polygon + 30 m (GPS tolerance, as in the spec example)
--      UNION a 50 m circle round the key point.
--    The ref.zone rows stay deduplicated; the margin is applied here.
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS mob.zone_area CASCADE;

CREATE TABLE mob.zone_area AS
WITH keyed AS (
    SELECT pz.plan_id,
           pz.zone_id,
           pz.role,
           z.geom_utm AS zone_geom,
           CASE
               WHEN pz.role = 'entrance' AND p.entrance_point_geom IS NOT NULL
                   THEN ST_Transform(p.entrance_point_geom, 32637)
               ELSE ST_Centroid(z.geom_utm)   -- pickup: the point itself;
                                              -- parking/dropoff: middle of the area
           END AS key_point
    FROM ref.plan_zone pz
    JOIN ref.zone  z ON z.zone_id = pz.zone_id
    LEFT JOIN ref.plans p ON p.plan_id = pz.plan_id
)
SELECT plan_id,
       zone_id,
       role,
       ST_Union(ST_Buffer(zone_geom, 30), ST_Buffer(key_point, 50)) AS geom_utm,
       key_point,
       ST_Contains(ST_Buffer(zone_geom, 30), key_point)            AS key_point_inside_polygon
FROM keyed;

ALTER TABLE mob.zone_area ADD PRIMARY KEY (plan_id, zone_id, role);
CREATE INDEX idx_zone_area_geom ON mob.zone_area USING gist (geom_utm);
ANALYZE mob.zone_area;

-- Check: every area contains its key point (expect 0 rows), and how many
-- key points were outside the original polygon (worth one line in the report)
SELECT plan_id, role FROM mob.zone_area WHERE NOT ST_Contains(geom_utm, key_point);
SELECT role,
       count(*)                                             AS areas,
       count(*) FILTER (WHERE NOT key_point_inside_polygon) AS key_point_outside_polygon
FROM mob.zone_area GROUP BY role ORDER BY role;

-- ---------------------------------------------------------------------
-- 2. Raw periods inside a zone, straight from MobilityDB
--    Each bus is joined only to its own plan's zones (fast), and
--    eDwithin(..., 0) skips bus/zone pairs that never touch.
--    tIntersects(traj, area) -> tbool over time
--    whenTrue(...)          -> tstzspanset: the periods it was true
--    spans(...)             -> one tstzspan per period -> enter/exit
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS mob.zone_visit_raw CASCADE;

CREATE TABLE mob.zone_visit_raw AS
WITH inside AS (
    SELECT r.b_id, r.run_no, za.plan_id, za.zone_id, za.role,
           whenTrue(tIntersects(r.traj, za.geom_utm)) AS periods
    FROM mob.bus_run r
    JOIN ref.bus_plan_3nf bp ON bp.b_id = r.b_id
    JOIN mob.zone_area    za ON za.plan_id = bp.plan_id
    WHERE eDwithin(r.traj, za.geom_utm, 0)
)
SELECT i.b_id, i.run_no, i.plan_id, i.zone_id, i.role,
       lower(s) AS enter_ts,
       upper(s) AS exit_ts
FROM inside i
CROSS JOIN LATERAL unnest(spans(i.periods)) AS s
WHERE i.periods IS NOT NULL;

-- ---------------------------------------------------------------------
-- 3. Visits: merge raw periods of the same bus and zone that are less than
--    2 minutes (simulated) apart. A bus manoeuvring at the edge of a zone
--    goes in and out several times; that is one visit, not seven.
--    2 min = about 2 report intervals, so it only glues GPS "flicker".
--    is_stop: the bus stayed >= 30 s. Shorter visits are pass-throughs.
--    Why 30 s: a pickup area is a 100 m wide circle; a bus driving
--    through at 20 km/h is inside for ~18 s. Reports come every ~50-60 s
--    (simulated), so a measured dwell can be up to one interval shorter
--    than the real stop: a 60 s threshold would miss real short stops.
--    Measured: median speed inside the pickup area is ~4 km/h (buses stop).
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS mob.zone_visit CASCADE;

CREATE TABLE mob.zone_visit AS
WITH ordered AS (
    SELECT *,
           LAG(exit_ts) OVER w AS prev_exit
    FROM mob.zone_visit_raw
    WINDOW w AS (PARTITION BY b_id, run_no, zone_id, role ORDER BY enter_ts)
),
islands AS (
    SELECT *,
           sum(CASE WHEN prev_exit IS NULL
                      OR enter_ts - prev_exit > interval '2 minutes'
                    THEN 1 ELSE 0 END)
               OVER (PARTITION BY b_id, run_no, zone_id, role ORDER BY enter_ts) AS visit_no
    FROM ordered
)
SELECT b_id, run_no, plan_id, zone_id, role, visit_no,
       min(enter_ts)                                   AS enter_ts,
       max(exit_ts)                                    AS exit_ts,
       max(exit_ts) - min(enter_ts)                    AS dwell,
       EXTRACT(EPOCH FROM max(exit_ts) - min(enter_ts)) AS dwell_s,
       count(*)                                        AS raw_periods,
       EXTRACT(EPOCH FROM max(exit_ts) - min(enter_ts)) >= 30 AS is_stop
FROM islands
GROUP BY b_id, run_no, plan_id, zone_id, role, visit_no;

ALTER TABLE mob.zone_visit ADD PRIMARY KEY (b_id, run_no, zone_id, role, visit_no);
CREATE INDEX idx_zone_visit_plan_role ON mob.zone_visit (plan_id, role);

-- ---------------------------------------------------------------------
-- 4. Summary: EVERY bus of every plan x every zone of its plan.
--    Starts from ref.bus_plan_3nf (all 2,090 buses), not from the
--    trajectories, so buses that never reported (no-shows) are included.
--    main visit = the longest visit of that role (the real stop).
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW mob.bus_zone_summary AS
WITH main AS (
    SELECT DISTINCT ON (b_id, run_no, role)
           b_id, run_no, role, enter_ts, exit_ts, dwell_s, is_stop
    FROM mob.zone_visit
    ORDER BY b_id, run_no, role, dwell_s DESC
),
agg AS (
    SELECT b_id, run_no, role,
           count(*)                         AS visits,
           count(*) FILTER (WHERE is_stop)  AS stops,
           sum(dwell_s)                     AS total_dwell_s
    FROM mob.zone_visit
    GROUP BY b_id, run_no, role
)
SELECT bp.b_id,
       r.run_no,
       bp.plan_id,
       za.role,
       r.b_id IS NOT NULL                              AS has_trajectory,
       coalesce(a.visits, 0)                           AS visits,
       coalesce(a.stops, 0)                            AS stops,
       m.enter_ts                                      AS main_enter,
       m.exit_ts                                       AS main_exit,
       round((coalesce(m.dwell_s, 0) / 60)::numeric, 1)       AS main_dwell_min,
       round((coalesce(a.total_dwell_s, 0) / 60)::numeric, 1) AS total_dwell_min
FROM ref.bus_plan_3nf bp
JOIN mob.zone_area    za ON za.plan_id = bp.plan_id
LEFT JOIN mob.bus_run r  ON r.b_id = bp.b_id
LEFT JOIN agg  a ON a.b_id = r.b_id AND a.run_no = r.run_no AND a.role = za.role
LEFT JOIN main m ON m.b_id = r.b_id AND m.run_no = r.run_no AND m.role = za.role;

-- ---------------------------------------------------------------------
-- 5. One row per bus: did it do its trip, and did it pass its gate?
--    used_gate: a visit to the plan's own entrance area between arriving
--    at the pickup and arriving at the drop-off. In this data the gate
--    point is usually right next to the pickup (median 16 m; the areas
--    overlap for 36 of 56 plans), so the gate visit often overlaps the
--    pickup stop itself and must not be required to start after it.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW mob.bus_trip_status AS
WITH s AS (
    SELECT b_id, run_no, plan_id,
           bool_or(has_trajectory)                                 AS has_trajectory,
           max(main_enter) FILTER (WHERE role = 'pickup'  AND stops > 0) AS pickup_enter,
           max(main_exit)  FILTER (WHERE role = 'pickup'  AND stops > 0) AS pickup_exit,
           max(main_enter) FILTER (WHERE role = 'dropoff' AND stops > 0) AS dropoff_enter,
           bool_or(role = 'entrance')                              AS plan_has_entrance
    FROM mob.bus_zone_summary
    GROUP BY b_id, run_no, plan_id
)
SELECT s.*,
       EXISTS (
           SELECT 1 FROM mob.zone_visit v
           WHERE v.b_id = s.b_id AND v.run_no = s.run_no AND v.role = 'entrance'
             AND v.exit_ts >= s.pickup_enter AND v.enter_ts <= s.dropoff_enter
       ) AS used_gate,
       CASE
           WHEN NOT s.has_trajectory                       THEN 'no_data'
           WHEN s.pickup_exit IS NULL AND s.dropoff_enter IS NULL
                                                           THEN 'never_reached_pickup'
           WHEN s.pickup_exit IS NULL                      THEN 'no_pickup_stop'
           WHEN s.dropoff_enter IS NULL                    THEN 'no_dropoff_stop'
           WHEN s.dropoff_enter < s.pickup_exit            THEN 'dropoff_before_pickup'
           ELSE 'trip_complete'
       END AS trip_status
FROM s;

-- ---------------------------------------------------------------------
-- Checks (copy results into the report)
-- ---------------------------------------------------------------------

-- a) Raw periods vs merged visits vs real stops
SELECT (SELECT count(*) FROM mob.zone_visit_raw)              AS raw_periods,
       (SELECT count(*) FROM mob.zone_visit)                  AS visits,
       (SELECT count(*) FROM mob.zone_visit WHERE is_stop)    AS stops;

-- b) Coverage per zone (all buses of the plans, including no-shows)
SELECT role,
       count(*)                                    AS buses,
       count(*) FILTER (WHERE has_trajectory)      AS with_data,
       count(*) FILTER (WHERE stops > 0)           AS stopped_there,
       round(100.0 * count(*) FILTER (WHERE stops > 0)
             / NULLIF(count(*) FILTER (WHERE has_trajectory), 0), 1) AS pct_of_buses_with_data,
       round(avg(main_dwell_min) FILTER (WHERE stops > 0), 1)        AS avg_stop_min
FROM mob.bus_zone_summary
GROUP BY role
ORDER BY array_position(ARRAY['get_parking','pickup','entrance','dropoff','set_parking'], role);

-- c) Trip status of every bus (compare no_data with the simulator's no_show count)
SELECT trip_status, count(*) AS buses
FROM mob.bus_trip_status
GROUP BY trip_status
ORDER BY buses DESC;

-- d) Complete trips that did NOT pass their own gate between pickup and drop-off
--    (candidates for the simulator's wrong_entrance fault)
SELECT count(*) AS complete_trips,
       count(*) FILTER (WHERE NOT used_gate AND plan_has_entrance) AS without_own_gate
FROM mob.bus_trip_status
WHERE trip_status = 'trip_complete';

-- e) Parking: when there is no parking visit, how far was the first report?
--    (if trackers only start reporting once the bus moves, the first point
--    is already outside the parking area; that explains a missing visit)
SELECT count(*)                                                     AS bus_runs_without_parking_visit,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY d)::numeric) AS median_first_point_m,
       round(max(d)::numeric)                                        AS max_first_point_m
FROM (
    SELECT ST_Distance(startValue(r.traj), za.geom_utm) AS d
    FROM mob.bus_run r
    JOIN ref.bus_plan_3nf bp ON bp.b_id = r.b_id
    JOIN mob.zone_area za ON za.plan_id = bp.plan_id AND za.role = 'get_parking'
    WHERE NOT EXISTS (SELECT 1 FROM mob.zone_visit v
                      WHERE v.b_id = r.b_id AND v.run_no = r.run_no
                        AND v.role = 'get_parking')
) x;

-- f) Sample: one bus, its visits in time order
SELECT b_id, run_no, role, visit_no, enter_ts, exit_ts, dwell, raw_periods, is_stop
FROM mob.zone_visit
WHERE (b_id, run_no) = (SELECT b_id, run_no FROM mob.zone_visit_raw
                        GROUP BY 1, 2 ORDER BY count(*) DESC LIMIT 1)
ORDER BY enter_ts, role;
