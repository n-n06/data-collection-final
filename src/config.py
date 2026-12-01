import os
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = Path(os.getenv("VOCADB_DATA_DIR", ROOT / "data"))
SCHEMA_FILE = ROOT / "sql" / "schema.sql"
RAW_FILE = DATA_DIR / "raw_albums.json"
CLEAN_FILE = DATA_DIR / "clean_albums.csv"

DB = {
    "host": os.getenv("VOCADB_DB_HOST"),
    "port": int(os.getenv("VOCADB_DB_PORT", 5432)),
    "dbname": os.getenv("VOCADB_DB_NAME"),
    "user": os.getenv("VOCADB_DB_USER"),
    "password": os.getenv("VOCADB_DB_PASSWORD"),
}
