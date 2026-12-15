CREATE SCHEMA IF NOT EXISTS raw;
CREATE SCHEMA IF NOT EXISTS ref;

CREATE TABLE IF NOT EXISTS raw.position (
    position_id  bigserial PRIMARY KEY,
    b_id         bigint,
    st           bigint,
    dt           bigint,
    lt           double precision,
    ln           double precision,
    sp           real,
    ang          smallint,
    run_no       integer,
    payload      jsonb NOT NULL,
    ingested_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS raw.load_audit (
    batch_id     bigserial PRIMARY KEY,
    batch_time   timestamptz NOT NULL DEFAULT now(),
    row_count    integer NOT NULL,
    first_st     bigint,
    last_st      bigint
);

CREATE TABLE IF NOT EXISTS raw.sim_status (
    status_id     bigserial PRIMARY KEY,
    polled_at     timestamptz NOT NULL DEFAULT now(),
    running       boolean,
    finished      boolean,
    runs          integer,
    window_start  bigint,
    window_end    bigint,
    speed_factor  double precision,
    active_buses  integer,
    raw_status    jsonb NOT NULL
);

CREATE TABLE IF NOT EXISTS ref.plans (
    plan_id               text PRIMARY KEY,
    owner_company_name    text,
    owner_office_number   text,
    plan_type_name        text,
    period                text,
    transport_type_name   text,
    number_of_buses       integer,
    allocated_haj         integer,
    timing_start_at       text,
    timing_start_at_hijri text,
    timing_end_at         text,
    timing_end_at_hijri   text,
    get_parking_name      text,
    get_parking_geom      geometry(Geometry, 4326),
    set_parking_name      text,
    set_parking_geom      geometry(Geometry, 4326),
    start_point_name      text,
    start_point_geom      geometry(Geometry, 4326),
    entrance_name         text,
    entrance_point_geom   geometry(Geometry, 4326),
    entrance_polygon      geometry(Geometry, 4326),
    end_point_name        text,
    end_geom              geometry(Geometry, 4326),
    path_geom             geometry(Geometry, 4326),
    internal_path         geometry(Geometry, 4326),
    updated_at            text
);

CREATE TABLE IF NOT EXISTS ref.buses (
    bus_id          bigint PRIMARY KEY,
    service_company text,
    carrier_code    text,
    carrier_name_en text,
    plate           text,
    category        text,
    seats           integer
);

CREATE TABLE IF NOT EXISTS ref.bus_plans (
    bus_id_key          text PRIMARY KEY,
    b_id                bigint NOT NULL,
    plan_id             text NOT NULL,
    plate               text,
    seats               integer,
    category            text,
    carrier             text,
    company             text,
    owner_office_number text,
    plan_type           text,
    phase               text,
    transport_type      text,
    trips               integer,
    synthetic           boolean,
    raw_json            jsonb NOT NULL
);
