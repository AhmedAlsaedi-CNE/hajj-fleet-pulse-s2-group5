import os
import json
import time
import logging
import psycopg

from urllib.request import urlopen
from urllib.error import URLError
from psycopg.types.json import Jsonb
from websockets.sync.client import connect
from websockets.exceptions import ConnectionClosed, InvalidHandshake

BASE_URL = os.getenv("SIM_HTTP_URL", "http://localhost:8080")
WS_URL = os.getenv("SIM_WS_URL", "ws://localhost:8080/ws/positions")
DB_URL = os.getenv("DATABASE_URL", "postgresql://student:student@localhost:5432/transit")

os.makedirs("logs", exist_ok=True)

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s %(levelname)s %(message)s",
    handlers=[
        logging.FileHandler("logs/ingester.log", encoding="utf-8"),
        logging.StreamHandler()
    ]
)

insert_sql = """
    INSERT INTO raw.position
    (b_id, st, dt, lt, ln, sp, ang, payload)
    VALUES (%s, %s, %s, %s, %s, %s, %s, %s)
"""


def save_status(conn):
    try:
        with urlopen(BASE_URL + "/status", timeout=5) as response:
            status = json.loads(response.read().decode("utf-8"))
    except (URLError, OSError, ValueError) as error:
        logging.warning("Status request failed: %s", error)
        return None

    with conn.cursor() as cur:
        cur.execute("""
            INSERT INTO raw.sim_status
            (running, finished, runs, window_start, window_end, speed_factor, active_buses, raw_status)
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s)
        """, (
            status.get("running"),
            status.get("finished"),
            status.get("runs"),
            status.get("windowStart"),
            status.get("windowEnd"),
            status.get("speedFactor"),
            status.get("activeBuses"),
            Jsonb(status)
        ))

    conn.commit()
    logging.info(
        "Simulator status saved (runs=%s, running=%s, finished=%s)",
        status.get("runs"),
        status.get("running"),
        status.get("finished")
    )
    return status


def flush_batch(conn, batch):
    if not batch:
        return

    timestamps = [
        row[1] for row in batch
        if row[1] is not None
    ]

    with conn.cursor() as cur:
        cur.executemany(insert_sql, batch)

        cur.execute("""
            INSERT INTO raw.load_audit
            (row_count, first_st, last_st)
            VALUES (%s, %s, %s)
        """, (
            len(batch),
            min(timestamps) if timestamps else None,
            max(timestamps) if timestamps else None
        ))

    conn.commit()
    logging.info("Inserted %s records", len(batch))
    batch.clear()


def main():
    with psycopg.connect(DB_URL) as conn:
        logging.info("Connected to PostgreSQL!")

        batch = []
        retry_delay = 1
        last_flush = time.monotonic()

        save_status(conn)
        last_status = time.monotonic()

        try:
            while True:
                try:
                    with connect(WS_URL, open_timeout=5) as ws:
                        logging.info("Connected to simulator!")

                        while True:
                            try:
                                message = ws.recv(timeout=1)
                            except TimeoutError:
                                message = None

                            if message is not None:
                                retry_delay = 1
                                data = json.loads(message)
                                positions = data.get("positions") or {}

                                for position in positions.values():
                                    batch.append((
                                        position.get("bId"),
                                        position.get("st"),
                                        position.get("dt"),
                                        position.get("lt"),
                                        position.get("ln"),
                                        position.get("sp"),
                                        position.get("ang"),
                                        Jsonb(position)
                                    ))

                            if time.monotonic() - last_flush >= 2:
                                flush_batch(conn, batch)
                                last_flush = time.monotonic()

                            if time.monotonic() - last_status >= 60:
                                save_status(conn)
                                last_status = time.monotonic()

                except (ConnectionClosed, OSError, InvalidHandshake) as error:
                    flush_batch(conn, batch)

                    logging.warning("Disconnected: %s", error)
                    logging.info("Retrying in %s seconds", retry_delay)

                    retry_until = time.monotonic() + retry_delay

                    while time.monotonic() < retry_until:
                        if time.monotonic() - last_status >= 60:
                            save_status(conn)
                            last_status = time.monotonic()

                        time.sleep(1)

                    retry_delay = min(retry_delay * 2, 30)

        except KeyboardInterrupt:
            flush_batch(conn, batch)
            logging.info("Ingester stopped safely.")


if __name__ == "__main__":
    main()
