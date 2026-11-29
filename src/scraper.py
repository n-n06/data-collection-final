import json
import logging
from datetime import datetime, timezone

from playwright.sync_api import sync_playwright

from src.config import DATA_DIR, RAW_FILE

log = logging.getLogger(__name__)

BASE_URL = "https://itch.io/games/top-rated/genre-{}"
GENRES = [
    "action", "adventure", "platformer", "puzzle", "rpg",
    "horror", "simulation", "strategy", "visual-novel", "shooter",
]
GAMES_PER_GENRE = 72
MAX_IDLE_SCROLLS = 4

EXTRACT_JS = """
cells => cells.map(c => {
    const q = s => c.querySelector(s);
    const text = s => q(s) ? q(s).textContent.trim() : null;
    const rating = q('.game_rating');
    return {
        game_id: c.getAttribute('data-game_id'),
        title: text('a.title'),
        url: q('a.title') ? q('a.title').href : null,
        author: text('.game_author a'),
        description: q('.game_text') ? q('.game_text').getAttribute('title') : null,
        genre: text('.game_genre'),
        price: text('.price_value'),
        discount: text('.sale_tag'),
        rating_info: rating ? rating.getAttribute('data-tooltip') : null,
        rating_count: text('.rating_count'),
        platforms: [...c.querySelectorAll('.game_platform [title]')].map(e => e.getAttribute('title')),
        web: !!q('.web_flag'),
    };
})
"""


def scrape_genre(page, genre, limit=GAMES_PER_GENRE):
    page.goto(BASE_URL.format(genre), wait_until="domcontentloaded", timeout=60000)
    page.wait_for_selector("div.game_cell", timeout=30000)
    cells = page.locator("div.game_cell")

    idle = 0
    while cells.count() < limit and idle < MAX_IDLE_SCROLLS:
        before = cells.count()
        page.evaluate("window.scrollTo(0, document.body.scrollHeight)")
        try:
            page.wait_for_function(
                "n => document.querySelectorAll('div.game_cell').length > n", arg=before, timeout=8000
            )
            idle = 0
        except Exception:
            idle += 1
        log.info("genre=%s loaded %d cells", genre, cells.count())

    rows = cells.evaluate_all(EXTRACT_JS)[:limit]
    for row in rows:
        row["source_genre"] = genre
    return rows


def scrape(genres=GENRES, limit=GAMES_PER_GENRE, output=RAW_FILE):
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    scraped_at = datetime.now(timezone.utc).isoformat()
    records = []

    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True)
        page = browser.new_page(user_agent=(
            "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
            "(KHTML, like Gecko) Chrome/131.0 Safari/537.36"
        ))
        for genre in genres:
            try:
                rows = scrape_genre(page, genre, limit)
            except Exception:
                log.exception("failed to scrape genre %s", genre)
                continue
            log.info("genre=%s scraped %d games", genre, len(rows))
            records.extend(rows)
        browser.close()

    if not records:
        raise RuntimeError("scraper collected no records")

    for r in records:
        r["scraped_at"] = scraped_at
    output.write_text(json.dumps(records, ensure_ascii=False, indent=1))
    log.info("saved %d raw records to %s", len(records), output)
    return str(output)


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    scrape()
