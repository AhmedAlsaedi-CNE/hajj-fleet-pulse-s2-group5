import csv
import json
import psycopg

from urllib.request import urlopen
from psycopg import sql

DB_URL = "postgresql://student:student@localhost:5432/transit"
BASE_URL = "http://localhost:8080"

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


def load_bus_plan(conn):
    with conn.cursor() as cur:
        cur.execute("""
            CREATE TABLE IF NOT EXISTS ref.bus_plan (
                b_id BIGINT PRIMARY KEY,
                plan_id TEXT NOT NULL
            )
        """)

    offset = 0
    limit = 5000
    total_loaded = 0

    while True:
        url = f"{BASE_URL}/buses?limit={limit}&offset={offset}"

        with urlopen(url, timeout=30) as response:
            data = json.loads(response.read())

        items = data["items"]

        if not items:
            break

        rows = [
            (bus["bId"], bus["planId"])
            for bus in items
        ]

        with conn.cursor() as cur:
            cur.executemany("""
                INSERT INTO ref.bus_plan (b_id, plan_id)
                VALUES (%s, %s)
                ON CONFLICT (b_id)
                DO UPDATE SET plan_id = EXCLUDED.plan_id
            """, rows)

        conn.commit()

        total_loaded += len(items)
        offset += len(items)

        if offset >= data["total"]:
            break

    print(f"Bus-plan assignments: {total_loaded}")


with psycopg.connect(DB_URL) as conn:
    print("Connected to PostgreSQL!")

    conn.execute("CREATE SCHEMA IF NOT EXISTS ref")
    conn.commit()

    load_csv(conn, "data/plans.csv", "plans", "plan_id")
    load_csv(conn, "data/buses.csv", "buses", "bus_id")
    load_bus_plan(conn)

    print("Reference data loading completed!")
