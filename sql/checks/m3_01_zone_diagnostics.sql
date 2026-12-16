-- =====================================================================
-- Milestone 3 — diagnostics for zone events (read-only, changes nothing)
-- =====================================================================

-- 1. How big are the detection areas, per role? (km2)
SELECT role,
       count(*)                                         AS areas,
       round((min(ST_Area(geom_utm)) / 1e6)::numeric, 3) AS min_km2,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY ST_Area(geom_utm)) / 1e6)::numeric, 3) AS median_km2,
       round((max(ST_Area(geom_utm)) / 1e6)::numeric, 3) AS max_km2
FROM mob.zone_area
GROUP BY role ORDER BY role;

-- 2. Does a plan's entrance area overlap its pickup or drop-off area?
SELECT count(*)                                                       AS plans,
       count(*) FILTER (WHERE ST_Intersects(e.geom_utm, p.geom_utm)) AS entrance_overlaps_pickup,
       count(*) FILTER (WHERE ST_Intersects(e.geom_utm, d.geom_utm)) AS entrance_overlaps_dropoff,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY ST_Distance(e.key_point, p.key_point))::numeric)
                                                                      AS median_gate_to_pickup_m,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY ST_Distance(e.key_point, d.key_point))::numeric)
                                                                      AS median_gate_to_dropoff_m
FROM mob.zone_area e
JOIN mob.zone_area p ON p.plan_id = e.plan_id AND p.role = 'pickup'
JOIN mob.zone_area d ON d.plan_id = e.plan_id AND d.role = 'dropoff'
WHERE e.role = 'entrance';

-- 3. Complete trips without their gate: where WERE their entrance visits?
WITH t AS (
    SELECT * FROM mob.bus_trip_status
    WHERE trip_status = 'trip_complete' AND NOT used_gate AND plan_has_entrance
)
SELECT CASE
         WHEN NOT EXISTS (SELECT 1 FROM mob.zone_visit v
                          WHERE v.b_id = t.b_id AND v.run_no = t.run_no
                            AND v.role = 'entrance')             THEN 'no entrance visit at all'
         WHEN EXISTS (SELECT 1 FROM mob.zone_visit v
                      WHERE v.b_id = t.b_id AND v.run_no = t.run_no AND v.role = 'entrance'
                        AND v.exit_ts > t.pickup_exit
                        AND v.enter_ts < t.pickup_exit)          THEN 'entrance visit overlaps pickup exit'
         WHEN EXISTS (SELECT 1 FROM mob.zone_visit v
                      WHERE v.b_id = t.b_id AND v.run_no = t.run_no AND v.role = 'entrance'
                        AND v.enter_ts < t.dropoff_enter
                        AND v.exit_ts > t.dropoff_enter)         THEN 'entrance visit overlaps dropoff enter'
         WHEN EXISTS (SELECT 1 FROM mob.zone_visit v
                      WHERE v.b_id = t.b_id AND v.run_no = t.run_no AND v.role = 'entrance'
                        AND v.exit_ts <= t.pickup_exit)          THEN 'entrance only before pickup'
         ELSE 'entrance only after dropoff'
       END AS where_entrance,
       count(*) AS trips
FROM t
GROUP BY 1 ORDER BY 2 DESC;

-- 4. How long do buses really stay at pickup / drop-off? (main visit, seconds)
SELECT role,
       count(*) FILTER (WHERE main_dwell_min * 60 < 15)                 AS "<15s",
       count(*) FILTER (WHERE main_dwell_min * 60 >= 15  AND main_dwell_min * 60 < 30)  AS "15-30s",
       count(*) FILTER (WHERE main_dwell_min * 60 >= 30  AND main_dwell_min * 60 < 60)  AS "30-60s",
       count(*) FILTER (WHERE main_dwell_min * 60 >= 60  AND main_dwell_min * 60 < 120) AS "1-2min",
       count(*) FILTER (WHERE main_dwell_min * 60 >= 120)               AS ">=2min"
FROM mob.bus_zone_summary
WHERE visits > 0 AND role IN ('pickup', 'dropoff', 'entrance')
GROUP BY role ORDER BY role;

-- 5. Speed inside pickup / drop-off while there: do buses really stop?
--    (average speed of the trajectory restricted to the area, km/h)
SELECT za.role,
       round(percentile_cont(0.5) WITHIN GROUP (
             ORDER BY twAvg(speed(atGeometry(r.traj, za.geom_utm))) * 3.6)::numeric, 1) AS median_kmh_inside,
       count(*) AS bus_runs
FROM mob.bus_run r
JOIN ref.bus_plan_3nf bp ON bp.b_id = r.b_id
JOIN mob.zone_area za ON za.plan_id = bp.plan_id
WHERE za.role IN ('pickup', 'dropoff', 'entrance')
  AND eDwithin(r.traj, za.geom_utm, 0)
GROUP BY za.role ORDER BY za.role;
