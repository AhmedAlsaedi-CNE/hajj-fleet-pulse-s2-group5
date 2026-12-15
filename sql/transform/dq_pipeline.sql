TRUNCATE TABLE silver.position, dq.rejected_position;

WITH runs_src AS (
    SELECT DISTINCT
        COALESCE(s.runs, 1)::int AS run_no,
        s.window_start::bigint AS window_start_ms,
        COALESCE(s.speed_factor, 1.0)::double precision AS speed_factor
    FROM raw.sim_status s
    WHERE s.window_start IS NOT NULL
),
matched_runs AS (
    SELECT
        rp.position_id,
        rp.b_id AS b_id,
        rp.st,
        rp.dt,
        rp.lt,
        rp.ln,
        rp.sp,
        rp.ang,
        rp.ingested_at,
        (b.b_id IS NOT NULL) AS known_bus,
        COALESCE(r.run_no, rp.run_no, 1)::int AS run_no,
        r.window_start_ms,
        r.speed_factor,
        CASE
            WHEN r.window_start_ms IS NOT NULL
             AND rp.dt IS NOT NULL
             AND r.speed_factor IS NOT NULL
             AND (r.window_start_ms + (rp.dt - r.window_start_ms) * r.speed_factor) / 1000.0
                 BETWEEN -2147483648 AND 4102444800
                THEN to_timestamp((r.window_start_ms + (rp.dt - r.window_start_ms) * r.speed_factor) / 1000.0)
            ELSE NULL
        END AS sim_ts,
        CASE
            WHEN rp.lt IS NOT NULL AND rp.ln IS NOT NULL
                 AND rp.lt BETWEEN -90.0 AND 90.0
                 AND rp.ln BETWEEN -180.0 AND 180.0
                 AND NOT (rp.lt = 0 AND rp.ln = 0)
                THEN ST_SetSRID(ST_MakePoint(rp.ln, rp.lt), 4326)
            ELSE NULL
        END AS geom_cand,
        ROW_NUMBER() OVER (
            PARTITION BY rp.b_id, COALESCE(r.run_no, rp.run_no, 1), rp.dt
            ORDER BY rp.position_id ASC
        ) AS rn_bus_dt,
        ROW_NUMBER() OVER (
            PARTITION BY rp.b_id, rp.st, rp.dt, rp.lt, rp.ln
            ORDER BY rp.position_id ASC
        ) AS rn_exact
    FROM raw.position rp
    LEFT JOIN ref.bus_3nf b ON b.b_id = rp.b_id
    LEFT JOIN LATERAL (
        SELECT rs.*
        FROM runs_src rs
        WHERE rp.dt IS NOT NULL AND rs.window_start_ms <= rp.dt
        ORDER BY rs.window_start_ms DESC
        LIMIT 1
    ) r ON true
),
pre_filtered AS (
    SELECT
        m.*,
        CASE
            WHEN m.b_id IS NULL OR NOT m.known_bus
                THEN 'unknown_bus_id'
            WHEN m.st IS NULL OR m.dt IS NULL OR m.lt IS NULL OR m.ln IS NULL
                 OR (m.sp IS NOT NULL AND (m.sp < 0 OR m.sp > 220))
                 OR (m.ang IS NOT NULL AND (m.ang < 0 OR m.ang > 360))
                THEN 'missing_or_invalid_fields'
            WHEN (m.lt = 0 AND m.ln = 0)
                 OR m.geom_cand IS NULL
                 OR NOT (m.lt BETWEEN 15.0 AND 33.0 AND m.ln BETWEEN 34.0 AND 56.0)
                THEN 'zero_or_out_of_range_coords'
            WHEN ABS((m.st - m.dt)::double precision) > 86400000.0
                THEN 'skewed_clock'
            WHEN m.sim_ts IS NULL OR (m.st - m.dt) > 3600000
                THEN 'late_record'
            WHEN m.rn_exact > 1 OR m.rn_bus_dt > 1
                THEN 'duplicate_or_repeated_bus_dt'
            ELSE NULL
        END AS early_reject_reason
    FROM matched_runs m
),
valid_candidates AS (
    SELECT
        pf.*,
        LAG(pf.sim_ts) OVER (
            PARTITION BY pf.b_id, pf.run_no
            ORDER BY pf.sim_ts ASC, pf.position_id ASC
        ) AS prev_sim_ts,
        LAG(pf.geom_cand) OVER (
            PARTITION BY pf.b_id, pf.run_no
            ORDER BY pf.sim_ts ASC, pf.position_id ASC
        ) AS prev_geom
    FROM pre_filtered pf
    WHERE pf.early_reject_reason IS NULL
),
sequence_checked AS (
    SELECT
        vc.*,
        CASE
            WHEN vc.prev_sim_ts IS NOT NULL AND vc.sim_ts <= vc.prev_sim_ts
                THEN 'out_of_order_or_non_increasing_ts'
            WHEN vc.prev_sim_ts IS NOT NULL
             AND vc.prev_geom IS NOT NULL
             AND EXTRACT(EPOCH FROM (vc.sim_ts - vc.prev_sim_ts)) > 0
             AND (
                 ST_DistanceSphere(vc.geom_cand, vc.prev_geom) /
                 EXTRACT(EPOCH FROM (vc.sim_ts - vc.prev_sim_ts))
             ) * 3.6 > 180.0
                THEN 'impossible_jump'
            ELSE NULL
        END AS seq_reject_reason
    FROM valid_candidates vc
),
final_decisions AS (
    SELECT
        pf.position_id,
        pf.b_id,
        pf.run_no,
        pf.st,
        pf.dt,
        pf.sim_ts,
        pf.lt,
        pf.ln,
        pf.sp,
        pf.ang,
        pf.geom_cand,
        pf.ingested_at,
        COALESCE(pf.early_reject_reason, sc.seq_reject_reason) AS reject_reason
    FROM pre_filtered pf
    LEFT JOIN sequence_checked sc ON sc.position_id = pf.position_id
),
ins_rejected AS (
    INSERT INTO dq.rejected_position (position_id, reason, run_no, sim_ts)
    SELECT
        fd.position_id,
        fd.reject_reason,
        fd.run_no,
        fd.sim_ts
    FROM final_decisions fd
    WHERE fd.reject_reason IS NOT NULL
    RETURNING position_id
)
INSERT INTO silver.position (
    position_id, b_id, bus_id_key, run_no, st, dt, sim_ts, lt, ln, sp, ang,
    geom, geom_utm, ingested_at
)
SELECT
    fd.position_id,
    fd.b_id,
    (
        SELECT bp.bus_id_key
        FROM ref.bus_plan_3nf bp
        LEFT JOIN ref.plan_3nf p ON p.plan_id = bp.plan_id
        WHERE bp.b_id = fd.b_id
          AND (
              p.timing_start_at IS NULL
              OR p.timing_end_at IS NULL
              OR p.timing_start_at !~ '^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}'
              OR p.timing_end_at !~ '^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}'
              OR (
                  fd.sim_ts >= (p.timing_start_at::timestamptz - interval '6 hours')
                  AND fd.sim_ts <= (p.timing_end_at::timestamptz + interval '6 hours')
              )
          )
        ORDER BY bp.trips DESC NULLS LAST, bp.bus_id_key
        LIMIT 1
    ) AS bus_id_key,
    fd.run_no,
    fd.st,
    fd.dt,
    fd.sim_ts,
    fd.lt,
    fd.ln,
    fd.sp,
    fd.ang,
    fd.geom_cand AS geom,
    ST_Transform(fd.geom_cand, 32637) AS geom_utm,
    COALESCE(fd.ingested_at, now()) AS ingested_at
FROM final_decisions fd
WHERE fd.reject_reason IS NULL;
