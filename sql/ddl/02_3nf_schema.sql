CREATE SCHEMA IF NOT EXISTS ref;

CREATE TABLE IF NOT EXISTS ref.company (
    company_id    bigserial PRIMARY KEY,
    company_name  text NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS ref.office (
    office_id      bigserial PRIMARY KEY,
    office_number  text NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS ref.carrier (
    carrier_id       bigserial PRIMARY KEY,
    carrier_code     text,
    carrier_name_en  text NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS ref.plan_type (
    plan_type_id    bigserial PRIMARY KEY,
    plan_type_name  text NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS ref.transport_type (
    transport_type_id    bigserial PRIMARY KEY,
    transport_type_name  text NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS ref.zone (
    zone_id     bigserial PRIMARY KEY,
    zone_name   text,
    zone_kind   text NOT NULL CHECK (zone_kind IN ('parking', 'pickup', 'entrance', 'dropoff')),
    geom_4326   geometry(Geometry, 4326) NOT NULL,
    geom_utm    geometry(Geometry, 32637) NOT NULL,
    geom_wkt    text NOT NULL
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_zone_geom_wkt_md5 ON ref.zone (md5(geom_wkt));
CREATE INDEX IF NOT EXISTS idx_zone_geom_4326 ON ref.zone USING gist (geom_4326);
CREATE INDEX IF NOT EXISTS idx_zone_geom_utm  ON ref.zone USING gist (geom_utm);

CREATE TABLE IF NOT EXISTS ref.plan_3nf (
    plan_id               text PRIMARY KEY,
    company_id            bigint NOT NULL REFERENCES ref.company(company_id),
    office_id             bigint NOT NULL REFERENCES ref.office(office_id),
    plan_type_id          bigint NOT NULL REFERENCES ref.plan_type(plan_type_id),
    transport_type_id     bigint NOT NULL REFERENCES ref.transport_type(transport_type_id),
    period                text,
    number_of_buses       integer CHECK (number_of_buses IS NULL OR number_of_buses >= 0),
    allocated_haj         integer CHECK (allocated_haj IS NULL OR allocated_haj >= 0),
    timing_start_at       text,
    timing_start_at_hijri text,
    timing_end_at         text,
    timing_end_at_hijri   text,
    path_geom             geometry(Geometry, 4326),
    internal_path         geometry(Geometry, 4326),
    updated_at            text
);

CREATE INDEX IF NOT EXISTS idx_plan_3nf_company ON ref.plan_3nf (company_id);
CREATE INDEX IF NOT EXISTS idx_plan_3nf_office ON ref.plan_3nf (office_id);
CREATE INDEX IF NOT EXISTS idx_plan_3nf_plan_type ON ref.plan_3nf (plan_type_id);
CREATE INDEX IF NOT EXISTS idx_plan_3nf_transport_type ON ref.plan_3nf (transport_type_id);

CREATE TABLE IF NOT EXISTS ref.plan_zone (
    plan_id  text NOT NULL REFERENCES ref.plan_3nf(plan_id),
    zone_id  bigint NOT NULL REFERENCES ref.zone(zone_id),
    role     text NOT NULL CHECK (role IN ('get_parking', 'set_parking', 'pickup', 'entrance', 'dropoff')),
    PRIMARY KEY (plan_id, zone_id, role)
);

CREATE INDEX IF NOT EXISTS idx_plan_zone_zone ON ref.plan_zone (zone_id);

CREATE TABLE IF NOT EXISTS ref.bus_3nf (
    b_id        bigint PRIMARY KEY,
    company_id  bigint NOT NULL REFERENCES ref.company(company_id),
    carrier_id  bigint NOT NULL REFERENCES ref.carrier(carrier_id),
    plate       text NOT NULL,
    category    text,
    seats       integer CHECK (seats IS NULL OR seats >= 0)
);

CREATE INDEX IF NOT EXISTS idx_bus_3nf_company ON ref.bus_3nf (company_id);
CREATE INDEX IF NOT EXISTS idx_bus_3nf_carrier ON ref.bus_3nf (carrier_id);

CREATE TABLE IF NOT EXISTS ref.bus_plan_3nf (
    bus_id_key  text PRIMARY KEY,
    b_id        bigint NOT NULL REFERENCES ref.bus_3nf(b_id),
    plan_id     text NOT NULL REFERENCES ref.plan_3nf(plan_id),
    phase       text,
    trips       integer CHECK (trips IS NULL OR trips >= 0),
    synthetic   boolean NOT NULL DEFAULT false
);

CREATE INDEX IF NOT EXISTS idx_bus_plan_3nf_bus ON ref.bus_plan_3nf (b_id);
CREATE INDEX IF NOT EXISTS idx_bus_plan_3nf_plan ON ref.bus_plan_3nf (plan_id);
