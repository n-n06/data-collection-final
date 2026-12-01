import logging

import pandas as pd
import psycopg2
from psycopg2.extras import execute_values

from src.config import CLEAN_FILE, DB, SCHEMA_FILE

log = logging.getLogger(__name__)


def create_table(conn):
    """
    Run DDL command stored as SQL script to create the table
    """
    with conn.cursor() as cur:
        cur.execute(SCHEMA_FILE.read_text())
    conn.commit()
    log.info("table albums is ready")


def load(input_path=CLEAN_FILE):
    df = pd.read_csv(input_path, parse_dates=["release_date", "scraped_at"])
    df = df.astype(object).where(df.notna(), None)

    # the query is an upsert - insert unless the same album id exists
    # in that case - update all columns
    columns = list(df.columns)
    updates = ", ".join(f"{c} = EXCLUDED.{c}" for c in columns if c != "album_id")
    query = (
        f"INSERT INTO albums ({', '.join(columns)}) VALUES %s "
        f"ON CONFLICT (album_id) DO UPDATE SET {updates}"
    )

    # connect to postgres
    conn = psycopg2.connect(**DB)
    try:
        create_table(conn)
        with conn.cursor() as cur:
            execute_values(cur, query, df.itertuples(index=False, name=None))
            cur.execute("SELECT COUNT(*) FROM albums")
            total = cur.fetchone()[0]
        conn.commit()
    finally:
        conn.close()

    log.info("upserted %d records, table albums now has %d rows", len(df), total)
    return total


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    load()
