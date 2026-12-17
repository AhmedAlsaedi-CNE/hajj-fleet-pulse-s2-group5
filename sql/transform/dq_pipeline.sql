
BEGIN;

TRUNCATE TABLE silver.position, dq.rejected_position;

WITH runs_src AS (
    SELECT DISTINCT
        COALESCE(s.runs, 1)::int AS run_no,
        s.window_start::bigint AS window_start_ms,
        COALESCE(s.speed_factor, 1.0)::double precision
            AS speed_factor
    FROM raw.sim_status s
    WHERE s.window_start IS NOT NULL
),

matched_runs AS (
    SELECT
        rp.position_id,
        rp.b_id,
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
             AND (
                 r.window_start_ms +
                 (rp.dt - r.window_start_ms) * r.speed_factor
             ) / 1000.0 BETWEEN -2147483648 AND 4102444800
            THEN to_timestamp(
                (
                    r.window_start_ms +
                    (rp.dt - r.window_start_ms) * r.speed_factor
                ) / 1000.0
            )
            ELSE NULL
        END AS sim_ts,

        CASE
            WHEN rp.lt IS NOT NULL
             AND rp.ln IS NOT NULL
             AND rp.lt BETWEEN -90 AND 90
             AND rp.ln BETWEEN -180 AND 180
             AND NOT (rp.lt = 0 AND rp.ln = 0)
            THEN ST_SetSRID(
                ST_MakePoint(rp.ln, rp.lt), 4326
            )
            ELSE NULL
        END AS geom_cand,

        ROW_NUMBER() OVER (
            PARTITION BY
                rp.b_id,
                r.window_start_ms,
                rp.dt
            ORDER BY rp.position_id
        ) AS rn_bus_dt,

        ROW_NUMBER() OVER (
            PARTITION BY
                rp.b_id, rp.st, rp.dt, rp.lt, rp.ln
            ORDER BY rp.position_id
        ) AS rn_exact

    FROM raw.position rp

    LEFT JOIN ref.bus_3nf b
        ON b.b_id = rp.b_id

    LEFT JOIN LATERAL (
        SELECT rs.*
        FROM runs_src rs
        WHERE rs.window_start_ms <= rp.dt
        ORDER BY rs.window_start_ms DESC
        LIMIT 1
    ) r ON true
),

clock_profile AS (
    SELECT
        b_id,
        window_start_ms,
        COUNT(*) AS total_reports,

        COUNT(*) FILTER (
            WHERE ABS(st - dt) >= 60000
        ) AS skew_reports

    FROM matched_runs
    WHERE known_bus
      AND st IS NOT NULL
      AND dt IS NOT NULL

    GROUP BY b_id, window_start_ms
),

pre_filtered AS (
    SELECT
        m.*,

        CASE
            WHEN m.b_id IS NULL
              OR m.st IS NULL
              OR m.dt IS NULL
              OR m.lt IS NULL
              OR m.ln IS NULL
              OR m.sp IS NULL
              OR m.ang IS NULL
              OR m.sp NOT BETWEEN 0 AND 220
              OR m.ang NOT BETWEEN 0 AND 360
            THEN 'missing_or_invalid_fields'

            WHEN NOT m.known_bus
            THEN 'unknown_bus_id'

            WHEN m.geom_cand IS NULL
              OR NOT (
                  m.lt BETWEEN 15 AND 33
                  AND m.ln BETWEEN 34 AND 56
              )
            THEN 'zero_or_out_of_range_coords'

            WHEN m.rn_exact > 1
              OR m.rn_bus_dt > 1
            THEN 'duplicate_or_repeated_bus_dt'

            WHEN m.st - m.dt < -30000
              OR (
                  ABS(m.st - m.dt) >= 60000
                  AND cp.total_reports >= 3
                  AND cp.skew_reports::numeric
                      / cp.total_reports >= 0.5
              )
            THEN 'skewed_clock'

            WHEN m.st - m.dt > 30000
            THEN 'late_record'

            WHEN m.sim_ts IS NULL
            THEN 'missing_sim_ts'

            ELSE NULL
        END AS early_reject_reason

    FROM matched_runs m

    LEFT JOIN clock_profile cp
        ON cp.b_id = m.b_id
       AND cp.window_start_ms = m.window_start_ms
),

arrival_checked AS (
    SELECT
        pf.*,

        MAX(pf.sim_ts) OVER (
            PARTITION BY pf.b_id, pf.window_start_ms
            ORDER BY pf.position_id
            ROWS BETWEEN UNBOUNDED PRECEDING
                     AND 1 PRECEDING
        ) AS prev_arrival_ts

    FROM pre_filtered pf
    WHERE pf.early_reject_reason IS NULL
),

ordered_candidates AS (
    SELECT
        ac.*,

        CASE
            WHEN ac.prev_arrival_ts IS NOT NULL
             AND ac.sim_ts <= ac.prev_arrival_ts
            THEN 'out_of_order_or_non_increasing_ts'
            ELSE NULL
        END AS arrival_reject_reason

    FROM arrival_checked ac
),


valid_candidates AS (
    SELECT
        oc.*,
        LAG(oc.sim_ts) OVER w AS prev_sim_ts,
        LAG(oc.geom_cand) OVER w AS prev_geom,
        LEAD(oc.sim_ts) OVER w AS next_sim_ts,
        LEAD(oc.geom_cand) OVER w AS next_geom

    FROM ordered_candidates oc
    WHERE oc.arrival_reject_reason IS NULL

    WINDOW w AS (
        PARTITION BY oc.b_id, oc.window_start_ms
        ORDER BY oc.sim_ts, oc.position_id
    )
),

jump_speeds AS (
    SELECT
        vc.*,

        ST_DistanceSphere(prev_geom, geom_cand)
        / NULLIF(EXTRACT(EPOCH FROM
            (sim_ts - prev_sim_ts)), 0)
        * 3.6 AS incoming_kmh,

        ST_DistanceSphere(geom_cand, next_geom)
        / NULLIF(EXTRACT(EPOCH FROM
            (next_sim_ts - sim_ts)), 0)
        * 3.6 AS outgoing_kmh,

        ST_DistanceSphere(prev_geom, next_geom)
        / NULLIF(EXTRACT(EPOCH FROM
            (next_sim_ts - prev_sim_ts)), 0)
        * 3.6 AS bypass_kmh

    FROM valid_candidates vc
),

isolated_jumps AS (
    SELECT
        js.*,
        COALESCE(
            incoming_kmh > 180
            AND outgoing_kmh > 180
            AND bypass_kmh <= 180,
            false
        ) AS isolated_jump

    FROM jump_speeds js
),

jump_context AS (
    SELECT
        ij.*,
        LAG(isolated_jump) OVER (
            PARTITION BY b_id, window_start_ms
            ORDER BY sim_ts, position_id
        ) AS previous_isolated_jump

    FROM isolated_jumps ij
),

sequence_checked AS (
    SELECT
        jc.*,
        CASE
            WHEN isolated_jump
                THEN 'impossible_jump'

            WHEN incoming_kmh > 180
             AND NOT COALESCE(
                 previous_isolated_jump, false
             )
                THEN 'impossible_jump'

            ELSE NULL
        END AS seq_reject_reason

    FROM jump_context jc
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

        COALESCE(
            pf.early_reject_reason,
            oc.arrival_reject_reason,
            sc.seq_reject_reason
        ) AS reject_reason

    FROM pre_filtered pf

    LEFT JOIN ordered_candidates oc
        ON oc.position_id = pf.position_id

    LEFT JOIN sequence_checked sc
        ON sc.position_id = pf.position_id
),

ins_rejected AS (
    INSERT INTO dq.rejected_position (
        position_id,
        reason,
        run_no,
        sim_ts
    )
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
    position_id,
    b_id,
    bus_id_key,
    run_no,
    st,
    dt,
    sim_ts,
    lt,
    ln,
    sp,
    ang,
    geom,
    geom_utm,
    ingested_at
)

SELECT
    fd.position_id,
    fd.b_id,

    (
        SELECT bp.bus_id_key

        FROM ref.bus_plan_3nf bp

        LEFT JOIN ref.plan_3nf p
            ON p.plan_id = bp.plan_id

        WHERE bp.b_id = fd.b_id
          AND (
              p.timing_start_at IS NULL
              OR p.timing_end_at IS NULL
              OR p.timing_start_at
                  !~ '^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}'
              OR p.timing_end_at
                  !~ '^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}'
              OR (
                  fd.sim_ts >= (
                      p.timing_start_at::timestamptz
                      - interval '6 hours'
                  )
                  AND fd.sim_ts <= (
                      p.timing_end_at::timestamptz
                      + interval '6 hours'
                  )
              )
          )

        ORDER BY bp.trips DESC NULLS LAST,
                 bp.bus_id_key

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

COMMIT;
