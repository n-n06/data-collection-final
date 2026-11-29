import os
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = Path(os.getenv("ITCH_DATA_DIR", ROOT / "data"))
SCHEMA_FILE = ROOT / "sql" / "schema.sql"
RAW_FILE = DATA_DIR / "raw_games.json"
CLEAN_FILE = DATA_DIR / "clean_games.csv"

DB = {
    "host": os.getenv("ITCH_DB_HOST", "localhost"),
    "port": int(os.getenv("ITCH_DB_PORT", "5432")),
    "dbname": os.getenv("ITCH_DB_NAME", "itch"),
    "user": os.getenv("ITCH_DB_USER", "airflow"),
    "password": os.getenv("ITCH_DB_PASSWORD", "airflow_pw"),
}
