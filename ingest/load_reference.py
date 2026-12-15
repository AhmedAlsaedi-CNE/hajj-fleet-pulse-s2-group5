import os
import csv
import json
import psycopg

from urllib.request import urlopen
from psycopg import sql

DB_URL = os.getenv("DATABASE_URL", "postgresql://student:student@localhost:5432/transit")
BASE_URL = os.getenv("SIM_HTTP_URL", "http://localhost:8080")
DATA_DIR = os.getenv("REF_DATA_DIR", "data")

geometry_columns = {
    "get_parking_geom",
    "set_parking_geom",
    "start_point_geom",
    "entrance_point_geom",
    "entrance_polygon",
    "end_geom",
    "path_geom",
    "internal_path"
}

integer_columns = {
    "number_of_buses",
    "allocated_haj",
    "seats"
}


def load_csv(conn, filename, table, primary_key):
    with open(filename, encoding="utf-8-sig", newline="") as file:
        reader = csv.DictReader(file)
        columns = reader.fieldnames
        rows = list(reader)

    definitions = []

    for column in columns:
        if column in geometry_columns:
            data_type = "geometry(Geometry, 4326)"
        elif column == "bus_id":
            data_type = "BIGINT"
        elif column in integer_columns:
            data_type = "INTEGER"
        else:
            data_type = "TEXT"

        definitions.append(
            sql.SQL("{} {}").format(
                sql.Identifier(column),
                sql.SQL(data_type)
            )
        )

    definitions.append(
        sql.SQL("PRIMARY KEY ({})").format(
            sql.Identifier(primary_key)
        )
    )

    with conn.cursor() as cur:
        cur.execute(
            sql.SQL("CREATE TABLE IF NOT EXISTS ref.{} ({})").format(
                sql.Identifier(table),
                sql.SQL(", ").join(definitions)
            )
        )

        placeholders = [
            sql.SQL("ST_GeomFromText(%s, 4326)")
            if column in geometry_columns
            else sql.SQL("%s")
            for column in columns
        ]

        query = sql.SQL("""
            INSERT INTO ref.{} ({})
            VALUES ({})
            ON CONFLICT DO NOTHING
        """).format(
            sql.Identifier(table),
            sql.SQL(", ").join(map(sql.Identifier, columns)),
            sql.SQL(", ").join(placeholders)
        )

        values = [
            tuple(row[column] or None for column in columns)
            for row in rows
        ]

        cur.executemany(query, values)

    conn.commit()
    print(f"{filename}: processed {len(rows)} rows")


def load_bus_plans(conn):
    offset = 0
    limit = 5000
    total_loaded = 0

    while True:
        url = f"{BASE_URL}/buses?limit={limit}&offset={offset}"

        with urlopen(url, timeout=30) as response:
            data = json.loads(response.read().decode("utf-8"))

        items = data.get("items") or []

        if not items:
            break

        rows = [
            (
                bus.get("busId") or f"{bus.get('planId')}:{bus.get('bId')}",
                bus.get("bId"),
                bus.get("planId"),
                bus.get("plate"),
                bus.get("seats"),
                bus.get("category"),
                bus.get("carrier"),
                bus.get("company"),
                bus.get("ownerOfficeNumber"),
                bus.get("planType"),
                bus.get("phase"),
                bus.get("transportType"),
                bus.get("trips"),
                bool(bus.get("synthetic", False)),
                json.dumps(bus, ensure_ascii=False)
            )
            for bus in items
        ]

        with conn.cursor() as cur:
            cur.executemany("""
                INSERT INTO ref.bus_plans (
                    bus_id_key, b_id, plan_id, plate, seats, category,
                    carrier, company, owner_office_number, plan_type,
                    phase, transport_type, trips, synthetic, raw_json
                )
                VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s::jsonb)
                ON CONFLICT (bus_id_key)
                DO UPDATE SET
                    b_id = EXCLUDED.b_id,
                    plan_id = EXCLUDED.plan_id,
                    plate = EXCLUDED.plate,
                    seats = EXCLUDED.seats,
                    category = EXCLUDED.category,
                    carrier = EXCLUDED.carrier,
                    company = EXCLUDED.company,
                    owner_office_number = EXCLUDED.owner_office_number,
                    plan_type = EXCLUDED.plan_type,
                    phase = EXCLUDED.phase,
                    transport_type = EXCLUDED.transport_type,
                    trips = EXCLUDED.trips,
                    synthetic = EXCLUDED.synthetic,
                    raw_json = EXCLUDED.raw_json
            """, rows)

        conn.commit()

        total_loaded += len(items)
        offset += len(items)

        if offset >= data.get("total", 0):
            break

    print(f"Bus-plan assignments in ref.bus_plans: {total_loaded}")


def populate_3nf(conn):
    with conn.cursor() as cur:
        cur.execute("""
            INSERT INTO ref.company (company_name)
            SELECT DISTINCT company_name
            FROM (
                SELECT NULLIF(BTRIM(owner_company_name), '') AS company_name FROM ref.plans
                UNION
                SELECT NULLIF(BTRIM(service_company), '') AS company_name FROM ref.buses
                UNION
                SELECT NULLIF(BTRIM(company), '') AS company_name FROM ref.bus_plans
            ) s
            WHERE company_name IS NOT NULL
            ON CONFLICT (company_name) DO NOTHING;

            INSERT INTO ref.office (office_number)
            SELECT DISTINCT office_number
            FROM (
                SELECT NULLIF(BTRIM(owner_office_number), '') AS office_number FROM ref.plans
                UNION
                SELECT NULLIF(BTRIM(owner_office_number), '') AS office_number FROM ref.bus_plans
            ) s
            WHERE office_number IS NOT NULL
            ON CONFLICT (office_number) DO NOTHING;

            INSERT INTO ref.carrier (carrier_code, carrier_name_en)
            SELECT DISTINCT ON (carrier_name_en)
                NULLIF(BTRIM(carrier_code), ''),
                carrier_name_en
            FROM (
                SELECT carrier_code, NULLIF(BTRIM(carrier_name_en), '') AS carrier_name_en
                FROM ref.buses
                UNION ALL
                SELECT NULL::text, NULLIF(BTRIM(carrier), '')
                FROM ref.bus_plans
            ) s
            WHERE carrier_name_en IS NOT NULL
            ORDER BY carrier_name_en, carrier_code NULLS LAST
            ON CONFLICT (carrier_name_en) DO NOTHING;

            INSERT INTO ref.plan_type (plan_type_name)
            SELECT DISTINCT plan_type_name
            FROM (
                SELECT NULLIF(BTRIM(plan_type_name), '') AS plan_type_name FROM ref.plans
                UNION
                SELECT NULLIF(BTRIM(plan_type), '') AS plan_type_name FROM ref.bus_plans
            ) s
            WHERE plan_type_name IS NOT NULL
            ON CONFLICT (plan_type_name) DO NOTHING;

            INSERT INTO ref.transport_type (transport_type_name)
            SELECT DISTINCT transport_type_name
            FROM (
                SELECT NULLIF(BTRIM(transport_type_name), '') AS transport_type_name FROM ref.plans
                UNION
                SELECT NULLIF(BTRIM(transport_type), '') AS transport_type_name FROM ref.bus_plans
            ) s
            WHERE transport_type_name IS NOT NULL
            ON CONFLICT (transport_type_name) DO NOTHING;

            INSERT INTO ref.plan_3nf (
                plan_id, company_id, office_id, plan_type_id, transport_type_id,
                period, number_of_buses, allocated_haj, timing_start_at,
                timing_start_at_hijri, timing_end_at, timing_end_at_hijri,
                path_geom, internal_path, updated_at
            )
            SELECT
                p.plan_id,
                c.company_id,
                o.office_id,
                pt.plan_type_id,
                tt.transport_type_id,
                p.period,
                p.number_of_buses,
                p.allocated_haj,
                p.timing_start_at,
                p.timing_start_at_hijri,
                p.timing_end_at,
                p.timing_end_at_hijri,
                p.path_geom,
                p.internal_path,
                p.updated_at
            FROM ref.plans p
            JOIN ref.company c ON c.company_name = COALESCE(NULLIF(BTRIM(p.owner_company_name), ''), 'UNKNOWN_COMPANY')
            JOIN ref.office o ON o.office_number = COALESCE(NULLIF(BTRIM(p.owner_office_number), ''), 'UNKNOWN_OFFICE')
            JOIN ref.plan_type pt ON pt.plan_type_name = COALESCE(NULLIF(BTRIM(p.plan_type_name), ''), 'UNKNOWN_PLAN_TYPE')
            JOIN ref.transport_type tt ON tt.transport_type_name = COALESCE(NULLIF(BTRIM(p.transport_type_name), ''), 'UNKNOWN_TRANSPORT_TYPE')
            ON CONFLICT (plan_id) DO NOTHING;

            WITH raw_zones AS (
                SELECT
                    COALESCE(NULLIF(BTRIM(get_parking_name), ''), 'get_parking') AS zone_name,
                    'parking'::text AS zone_kind,
                    'get_parking'::text AS role,
                    plan_id,
                    get_parking_geom AS geom_4326
                FROM ref.plans
                WHERE get_parking_geom IS NOT NULL

                UNION ALL

                SELECT
                    COALESCE(NULLIF(BTRIM(set_parking_name), ''), 'set_parking') AS zone_name,
                    'parking'::text AS zone_kind,
                    'set_parking'::text AS role,
                    plan_id,
                    set_parking_geom AS geom_4326
                FROM ref.plans
                WHERE set_parking_geom IS NOT NULL

                UNION ALL

                SELECT
                    COALESCE(NULLIF(BTRIM(start_point_name), ''), 'pickup') AS zone_name,
                    'pickup'::text AS zone_kind,
                    'pickup'::text AS role,
                    plan_id,
                    start_point_geom AS geom_4326
                FROM ref.plans
                WHERE start_point_geom IS NOT NULL

                UNION ALL

                SELECT
                    COALESCE(NULLIF(BTRIM(entrance_name), ''), 'entrance') AS zone_name,
                    'entrance'::text AS zone_kind,
                    'entrance'::text AS role,
                    plan_id,
                    COALESCE(entrance_polygon, entrance_point_geom) AS geom_4326
                FROM ref.plans
                WHERE COALESCE(entrance_polygon, entrance_point_geom) IS NOT NULL

                UNION ALL

                SELECT
                    COALESCE(NULLIF(BTRIM(end_point_name), ''), 'dropoff') AS zone_name,
                    'dropoff'::text AS zone_kind,
                    'dropoff'::text AS role,
                    plan_id,
                    end_geom AS geom_4326
                FROM ref.plans
                WHERE end_geom IS NOT NULL
            ),
            prepared_zones AS (
                SELECT
                    plan_id,
                    role,
                    zone_name,
                    zone_kind,
                    ST_Multi(ST_CollectionExtract(ST_MakeValid(geom_4326))) AS geom_4326,
                    ST_Transform(ST_MakeValid(geom_4326), 32637) AS geom_utm,
                    ST_AsText(ST_MakeValid(geom_4326)) AS geom_wkt
                FROM raw_zones
            ),
            ins_zones AS (
                INSERT INTO ref.zone (zone_name, zone_kind, geom_4326, geom_utm, geom_wkt)
                SELECT DISTINCT ON (md5(geom_wkt))
                    zone_name,
                    zone_kind,
                    geom_4326,
                    geom_utm,
                    geom_wkt
                FROM prepared_zones
                WHERE geom_wkt IS NOT NULL
                ORDER BY md5(geom_wkt), zone_name
                ON CONFLICT (md5(geom_wkt)) DO NOTHING
                RETURNING zone_id, geom_wkt
            ),
            all_zones AS (
                SELECT zone_id, geom_wkt FROM ins_zones
                UNION
                SELECT zone_id, geom_wkt FROM ref.zone
            )
            INSERT INTO ref.plan_zone (plan_id, zone_id, role)
            SELECT DISTINCT
                pz.plan_id,
                az.zone_id,
                pz.role
            FROM prepared_zones pz
            JOIN ref.plan_3nf p3 ON p3.plan_id = pz.plan_id
            JOIN all_zones az ON md5(az.geom_wkt) = md5(pz.geom_wkt)
            ON CONFLICT (plan_id, zone_id, role) DO NOTHING;

            INSERT INTO ref.bus_3nf (b_id, company_id, carrier_id, plate, category, seats)
            SELECT DISTINCT ON (b.bus_id)
                b.bus_id,
                c.company_id,
                cr.carrier_id,
                COALESCE(NULLIF(BTRIM(b.plate), ''), 'UNKNOWN_PLATE'),
                b.category,
                b.seats
            FROM ref.buses b
            JOIN ref.company c ON c.company_name = COALESCE(NULLIF(BTRIM(b.service_company), ''), 'UNKNOWN_COMPANY')
            JOIN ref.carrier cr ON cr.carrier_name_en = COALESCE(NULLIF(BTRIM(b.carrier_name_en), ''), 'UNKNOWN_CARRIER')
            ON CONFLICT (b_id) DO NOTHING;

            INSERT INTO ref.bus_plan_3nf (bus_id_key, b_id, plan_id, phase, trips, synthetic)
            SELECT DISTINCT ON (bp.bus_id_key)
                bp.bus_id_key,
                bp.b_id,
                bp.plan_id,
                bp.phase,
                bp.trips,
                COALESCE(bp.synthetic, false)
            FROM ref.bus_plans bp
            JOIN ref.bus_3nf b ON b.b_id = bp.b_id
            JOIN ref.plan_3nf p ON p.plan_id = bp.plan_id
            ON CONFLICT (bus_id_key) DO NOTHING;
        """)
    conn.commit()
    print("3NF reference tables populated successfully!")


with psycopg.connect(DB_URL) as conn:
    print("Connected to PostgreSQL!")
    conn.execute("CREATE SCHEMA IF NOT EXISTS ref")
    conn.commit()

    load_csv(conn, os.path.join(DATA_DIR, "plans.csv"), "plans", "plan_id")
    load_csv(conn, os.path.join(DATA_DIR, "buses.csv"), "buses", "bus_id")
    load_bus_plans(conn)
    populate_3nf(conn)

    print("Reference data loading completed!")
