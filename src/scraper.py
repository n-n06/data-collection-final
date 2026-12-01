import json
import logging
from datetime import datetime, timezone

from playwright.sync_api import sync_playwright

from src.config import DATA_DIR, RAW_FILE

log = logging.getLogger(__name__)

BASE_URL = (
    "https://vocadb.net/Search?searchType=Album&artistParticipationStatus=Everything"
    "&childTags=false&childVoicebanks=false&discType=Unknown&draftsOnly=false&filter="
    "&page=1&pageSize=10&sort=RatingTotal&viewMode=Details"
)
TARGET_ALBUMS = 300
ROW = "table.table-striped tbody tr"
FIRST_LINK = "table.table-striped tbody tr td:nth-child(2) a"

EXTRACT_JS = """
rows => rows.map(r => {
    const cells = r.querySelectorAll('td');
    const link = cells[1].querySelector('a');
    const info = [...cells[1].querySelectorAll('small.extraInfo')].map(e => e.textContent.trim());
    const rating = cells[3].querySelector('span[title]');
    const count = cells[3].querySelector('br + span');
    const event = cells[2].querySelector('a');
    return {
        album_id: link ? link.getAttribute('href') : null,
        url: link ? link.href : null,
        name: link ? link.textContent.trim() : null,
        english_name: link ? link.getAttribute('title') : null,
        artists: info.length > 1 ? info[0] : null,
        disc_type: info.length ? info[info.length - 1] : null,
        release_date: cells[2].querySelector('span') ? cells[2].querySelector('span').textContent.trim() : null,
        event: event ? event.textContent.trim() : null,
        rating: rating ? rating.getAttribute('title') : null,
        rating_count: count ? count.textContent.trim() : null,
    };
})
"""


def next_page(page):
    next_btn = page.locator(".pagination").first.locator("li", has_text="Next")
    if "disabled" in (next_btn.get_attribute("class") or ""):
        return False

    first = page.locator(FIRST_LINK).first.get_attribute("href")
    next_btn.locator("a").click()
    page.wait_for_function(
        "([sel, old]) => { const a = document.querySelector(sel); return a && a.getAttribute('href') !== old; }",
        arg=[FIRST_LINK, first],
        timeout=30000,
    )
    return True


def scrape(target=TARGET_ALBUMS, output=RAW_FILE):
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    scraped_at = datetime.now(timezone.utc).isoformat()
    records = []

    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True)
        page = browser.new_page(user_agent=(
            "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
            "(KHTML, like Gecko) Chrome/131.0 Safari/537.36"
        ))
        page.goto(BASE_URL, wait_until="domcontentloaded", timeout=60000)
        page.wait_for_selector(ROW, timeout=30000)

        page_num = 1
        while True:
            rows = page.locator(ROW).evaluate_all(EXTRACT_JS)
            records.extend(rows)
            log.info("page=%d scraped %d albums, %d in total", page_num, len(rows), len(records))
            if len(records) >= target:
                break

            try:
                if not next_page(page):
                    log.info("reached the last page")
                    break
            except Exception:
                log.exception("failed to open page %d", page_num + 1)
                break
            page_num += 1
            page.wait_for_timeout(500)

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
