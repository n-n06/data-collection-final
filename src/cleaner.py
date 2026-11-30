import json
import logging
import re
from pathlib import Path

import pandas as pd

from src.config import CLEAN_FILE, RAW_FILE

log = logging.getLogger(__name__)

PLATFORMS = {
    "windows": "Windows",
    "macos": "macOS",
    "linux": "Linux",
    "android": "Android",
}
# regex pattern to parse ratings
RATING_RE = re.compile(r"([\d.]+) average rating from ([\d,]+) total rating")


def normalize_text(s):
    """
    Remove trailing spaces
    """
    if not isinstance(s, str):
        return None
    s = re.sub(r"\s+", " ", s.replace("​", "")).strip()
    return s or None


def parse_price(s):
    """
    Parse formatted price into float
    """
    if not isinstance(s, str):
        return 0.0
    m = re.search(r"\d+(?:[.,]\d+)?", s)
    return float(m.group().replace(",", ".")) if m else 0.0


def parse_discount(s):
    m = re.search(r"\d+", s) if isinstance(s, str) else None
    return int(m.group()) if m else 0


def parse_rating(s):
    m = RATING_RE.search(s) if isinstance(s, str) else None
    if not m:
        return None, None
    return float(m.group(1)), int(m.group(2).replace(",", ""))


def clean(input_path=RAW_FILE, output_path=CLEAN_FILE):
    # load data from JSON file
    df = pd.DataFrame(json.loads(Path(input_path).read_text()))
    log.info("loaded %d raw records", len(df))
    
    # convert id to number, drop empty titles and duplicates
    df["game_id"] = pd.to_numeric(df["game_id"], errors="coerce")
    df = df.dropna(subset=["game_id", "title", "url"])
    df["game_id"] = df["game_id"].astype("int64")
    df = df.drop_duplicates(subset="game_id", keep="first")
    log.info("%d records after removing duplicates and rows without id/title/url", len(df))

    # normalize string columns and impute 
    for col in ["title", "author", "description", "genre"]:
        df[col] = df[col].map(normalize_text)
    df["source_genre"] = df["source_genre"].str.replace("-", " ").str.title()
    df["genre"] = df["genre"].fillna(df["source_genre"])
    df["author"] = df["author"].fillna("Unknown")
    df["description"] = df["description"].fillna("")

    # parse prices and discounts
    df["price_usd"] = df["price"].map(parse_price).round(2)
    df["is_free"] = df["price_usd"] == 0
    df["discount_pct"] = df["discount"].map(parse_discount)

    # parse rating, number of reviews and drop empty values
    ratings = df["rating_info"].map(parse_rating)
    df["rating"] = ratings.str[0]
    df["rating_count"] = ratings.str[1]
    missing = df["rating"].isna().sum()
    df = df.dropna(subset=["rating", "rating_count"])
    df["rating_count"] = df["rating_count"].astype("int64")
    log.info("dropped %d records without rating", missing)

    for col, name in PLATFORMS.items():
        df[col] = df["platforms"].map(lambda ps, n=name: any(n in p for p in ps))
    df["web"] = df["web"].astype(bool)
    df["platform_count"] = df[list(PLATFORMS) + ["web"]].sum(axis=1)

    # utc timestamp of data scrapping
    df["scraped_at"] = pd.to_datetime(df["scraped_at"], utc=True)

    # final selection and write to CSV
    columns = [
        "game_id", "title", "url", "author", "description", "genre", "source_genre",
        "price_usd", "is_free", "discount_pct", "rating", "rating_count",
        "windows", "macos", "linux", "android", "web", "platform_count", "scraped_at",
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
