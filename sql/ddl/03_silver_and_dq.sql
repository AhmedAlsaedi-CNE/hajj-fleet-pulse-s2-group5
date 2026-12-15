CREATE SCHEMA IF NOT EXISTS dq;

DROP TABLE IF EXISTS silver.position CASCADE;
CREATE TABLE silver.position (
    position_id     bigint PRIMARY KEY,
    bid             bigint NOT NULL REFERENCES ref.bus_3nf(b_id),
    bus_id_key      text REFERENCES ref.bus_plan_3nf(bus_id_key),
    run_no          integer NOT NULL,
    st              bigint NOT NULL,
    dt              bigint NOT NULL,
    sim_ts          timestamptz NOT NULL,
    lt              double precision NOT NULL,
    ln              double precision NOT NULL,
    sp              real,
    ang             smallint,
    geom            geometry(Point, 4326) NOT NULL,
    geom_utm        geometry(Point, 32637) NOT NULL,
    ingested_at     timestamptz NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_silver_position_bus_run_ts ON silver.position (bid, run_no, sim_ts);
CREATE INDEX IF NOT EXISTS idx_silver_position_geom ON silver.position USING gist (geom);
CREATE INDEX IF NOT EXISTS idx_silver_position_geom_utm ON silver.position USING gist (geom_utm);

DROP TABLE IF EXISTS dq.rejected_position CASCADE;
CREATE TABLE dq.rejected_position (
    position_id     bigint NOT NULL,
    reason          text NOT NULL,
    run_no          integer,
    sim_ts          timestamptz,
    rejected_at     timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_dq_rejected_pos_id ON dq.rejected_position (position_id);
CREATE INDEX IF NOT EXISTS idx_dq_rejected_reason ON dq.rejected_position (reason);

DROP TABLE IF EXISTS dq.summary CASCADE;
DROP VIEW IF EXISTS dq.summary CASCADE;
CREATE VIEW dq.summary AS
SELECT
    date_trunc('hour', COALESCE(sim_ts, rejected_at)) AS hour_bucket,
    reason,
    count(*) AS rejected_count
FROM dq.rejected_position
GROUP BY 1, 2
ORDER BY 1 DESC, 3 DESC;
