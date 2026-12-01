import json
import logging
import re
from pathlib import Path

import pandas as pd

from src.config import CLEAN_FILE, RAW_FILE

log = logging.getLogger(__name__)

MIKU = "初音ミク"


def normalize_text(s):
    """
    Remove trailing spaces
    """
    if not isinstance(s, str):
        return None
    s = re.sub(r"\s+", " ", s.replace("​", "")).strip()
    return s or None


def parse_album_id(s):
    """
    Parse album id from link like /Al/79
    """
    m = re.search(r"/Al/(\d+)", s) if isinstance(s, str) else None
    return int(m.group(1)) if m else None


def split_artists(s):
    """
    Split "producers feat. vocalists" into 2 parts
    """
    if not isinstance(s, str):
        return None, None
    producers, _, vocalists = s.partition(" feat. ")
    return producers, vocalists or None


def clean(input_path=RAW_FILE, output_path=CLEAN_FILE):
    # load data from JSON file
    df = pd.DataFrame(json.loads(Path(input_path).read_text()))
    log.info("loaded %d raw records", len(df))

    # convert id to number, drop empty names and duplicates
    df["album_id"] = df["album_id"].map(parse_album_id)
    df = df.dropna(subset=["album_id", "name", "url"])
    df["album_id"] = df["album_id"].astype("int64")
    df = df.drop_duplicates(subset="album_id", keep="first")
    log.info("%d records after removing duplicates and rows without id/name/url", len(df))

    # normalize string columns and impute
    for col in ["name", "english_name", "artists", "disc_type", "event"]:
        df[col] = df[col].map(normalize_text)
    df["english_name"] = df["english_name"].fillna(df["name"])
    df["disc_type"] = df["disc_type"].fillna("Unknown")
    df["has_event"] = df["event"].notna()

    # split artists into producers and vocalists
    artists = df["artists"].map(split_artists)
    df["producers"] = artists.str[0].fillna("Unknown")
    df["vocalists"] = artists.str[1].fillna("Unknown")
    df["various_vocalists"] = df["vocalists"].str.lower().eq("various")
    df["features_miku"] = df["vocalists"].str.contains(MIKU, regex=False)

    # parse release date
    df["release_date"] = pd.to_datetime(df["release_date"], format="mixed", errors="coerce").dt.date
    df["release_year"] = pd.to_datetime(df["release_date"]).dt.year.astype("Int64")
    log.info("%d records without release date", df["release_date"].isna().sum())

    # parse rating, number of votes and drop empty values
    df["rating"] = pd.to_numeric(df["rating"], errors="coerce")
    df["rating_count"] = pd.to_numeric(df["rating_count"].str.replace(",", ""), errors="coerce")
    missing = df["rating"].isna().sum()
    df = df.dropna(subset=["rating", "rating_count"])
    df["rating_count"] = df["rating_count"].astype("int64")
    log.info("dropped %d records without rating", missing)

    # utc timestamp of data scrapping
    df["scraped_at"] = pd.to_datetime(df["scraped_at"], utc=True)

    # final selection and write to CSV
    columns = [
        "album_id", "name", "english_name", "url", "producers", "vocalists",
        "various_vocalists", "features_miku", "disc_type", "release_date", "release_year",
        "event", "has_event", "rating", "rating_count", "scraped_at",
    ]
    df = df[columns]
    df.to_csv(output_path, index=False)
    log.info("saved %d clean records to %s", len(df), output_path)

    if len(df) < 200:
        log.warning("only %d clean records, the project requires at least 200", len(df))
    return str(output_path)


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    clean()
