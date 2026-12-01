CREATE TABLE IF NOT EXISTS albums (
    album_id          INTEGER PRIMARY KEY,
    name              TEXT NOT NULL,
    english_name      TEXT NOT NULL,
    url               TEXT NOT NULL,
    producers         TEXT NOT NULL,
    vocalists         TEXT NOT NULL,
    various_vocalists BOOLEAN NOT NULL,
    features_miku     BOOLEAN NOT NULL,
    disc_type         TEXT NOT NULL,
    release_date      DATE,
    release_year      SMALLINT,
    event             TEXT,
    has_event         BOOLEAN NOT NULL,
    rating            NUMERIC(3, 2) NOT NULL,
    rating_count      INTEGER NOT NULL,
    scraped_at        TIMESTAMPTZ NOT NULL
);
