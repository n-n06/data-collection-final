import os
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = Path(os.getenv("ITCH_IO_DATA_DIR", ROOT / "data"))
SCHEMA_FILE = ROOT / "sql" / "schema.sql"
RAW_FILE = DATA_DIR / "raw_games.json"
CLEAN_FILE = DATA_DIR / "clean_games.csv"

DB = {
    "host": os.getenv("ITCH_IO_DB_HOST"),
    "port": int(os.getenv("ITCH_IO_DB_PORT", 5432)),
    "dbname": os.getenv("ITCH_IO_DB_NAME"),
    "user": os.getenv("ITCH_IO_DB_USER"),
    "password": os.getenv("ITCH_IO_DB_PASSWORD"),
}
