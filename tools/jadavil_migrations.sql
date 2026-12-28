-- Jadavil server-side schema, migration 1: seed candidates staging.
--
-- Run against the msbhorizons.com database (MySQL 5.7+ / MariaDB 10.3+,
-- utf8mb4). Additive and idempotent (CREATE TABLE IF NOT EXISTS); safe to
-- re-run.
--
-- Jadavil shares the database, `users` and `auth_tokens` with Lisanish, so
-- one Google/Apple account works across both apps. Every Jadavil table is
-- prefixed `jdv_` so nothing collides with Lisanish tables.
--
-- Later migrations add jdv_events, jdv_places, jdv_people, jdv_sources,
-- engagement and points tables (docs/plan.md).

SET NAMES utf8mb4;

-- Shared with Lisanish (track3). Created here only if Jadavil is deployed
-- to a database that does not have them yet.
CREATE TABLE IF NOT EXISTS users (
  id             INT UNSIGNED NOT NULL AUTO_INCREMENT,
  google_sub     VARCHAR(128) NULL,
  apple_sub      VARCHAR(128) NULL,
  email          VARCHAR(255) NULL,
  display_name   VARCHAR(128) NULL,
  is_premium     TINYINT      NOT NULL DEFAULT 0,
  premium_source VARCHAR(32)  NULL,
  created_at     DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at     DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uniq_google_sub (google_sub),
  UNIQUE KEY uniq_apple_sub  (apple_sub),
  KEY idx_email (email)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS auth_tokens (
  token         CHAR(64)     NOT NULL,
  user_id       INT UNSIGNED NOT NULL,
  created_at    DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  last_used_at  DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (token),
  KEY idx_user (user_id),
  KEY idx_last_used (last_used_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Staging for every machine-made event candidate (Wikipedia seed now, the
-- document parser in Phase 7). Admins verify / reject / merge here; "seed"
-- copies verified rows into jdv_events. Column names follow the
-- candidates.jsonl fields (tools/wiki_seed/README.md); nested people /
-- sources / pages are stored as JSON text.
CREATE TABLE IF NOT EXISTS jdv_seed_candidates (
  id                 BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  external_id        VARCHAR(96)  NOT NULL,          -- stable id from the tool, upsert key
  origin             VARCHAR(32)  NOT NULL,          -- wikipedia_onthisday | document_parser
  category           VARCHAR(16)  NOT NULL,          -- event | birth | death | observance
  section            VARCHAR(16)  NOT NULL DEFAULT 'general',  -- general | fatimid
  selected           TINYINT      NOT NULL DEFAULT 0,
  lang               VARCHAR(8)   NOT NULL DEFAULT 'en',
  title              VARCHAR(255) NOT NULL,
  summary            TEXT         NOT NULL,
  details            TEXT         NULL,

  -- Date. year = astronomical (1 BCE = 0); display_year = historical (-44 = 44 BC).
  date_year          INT          NULL,
  date_display_year  INT          NULL,
  date_month         TINYINT UNSIGNED NOT NULL,
  date_day           TINYINT UNSIGNED NOT NULL,
  date_precision     VARCHAR(12)  NOT NULL DEFAULT 'day',
  date_calendar      VARCHAR(12)  NOT NULL DEFAULT 'western',  -- calendar the source used
  recurring          TINYINT      NOT NULL DEFAULT 0,
  jdn                INT          NULL,
  hijri_year         INT          NULL,
  hijri_month        TINYINT UNSIGNED NULL,
  hijri_day          TINYINT UNSIGNED NULL,
  date_error         VARCHAR(255) NULL,

  -- Place (all optional; needs_location flags events without one).
  place_name         VARCHAR(255) NULL,
  place_area         VARCHAR(255) NULL,
  place_country      VARCHAR(128) NULL,
  place_region       VARCHAR(64)  NULL,
  place_lat          DECIMAL(9,6) NULL,
  place_lng          DECIMAL(9,6) NULL,
  place_precision    VARCHAR(12)  NULL,              -- exact | city | region | country
  place_wikidata     VARCHAR(16)  NULL,
  place_confidence   DECIMAL(4,3) NULL,
  place_method       VARCHAR(32)  NULL,
  needs_location     TINYINT      NOT NULL DEFAULT 0,

  people_json        MEDIUMTEXT   NOT NULL,          -- [{name, wikidata, description, wiki_url, role, confidence, method}]
  sources_json       MEDIUMTEXT   NOT NULL,          -- [{kind, title, url, revision, license, author, page, ...}]
  pages_json         MEDIUMTEXT   NULL,              -- linked pages, kept for re-enrichment

  relevance_baseline DECIMAL(4,3) NOT NULL DEFAULT 0.000,
  confidence         DECIMAL(4,3) NOT NULL DEFAULT 0.000,
  dedupe_key         VARCHAR(96)  NOT NULL,
  wikitext_matched   TINYINT      NOT NULL DEFAULT 0,
  payload_hash       CHAR(40)     NOT NULL,          -- sha1 of the submitted row; unchanged re-sends are no-ops

  -- Review workflow. Only status = 'new' rows are overwritten by re-submits.
  status             VARCHAR(12)  NOT NULL DEFAULT 'new',  -- new | verified | rejected | merged | seeded
  status_note        VARCHAR(255) NULL,
  merged_into        BIGINT UNSIGNED NULL,           -- jdv_events.id once that table exists
  reviewed_by        INT UNSIGNED NULL,              -- users.id
  reviewed_at        DATETIME     NULL,
  submitted_by       VARCHAR(32)  NOT NULL,          -- 'seed-token' or 'user:<id>'

  created_at         DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at         DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,

  PRIMARY KEY (id),
  UNIQUE KEY uniq_external (external_id),
  KEY idx_status_conf (status, confidence),
  KEY idx_month_day (date_month, date_day),
  KEY idx_dedupe (dedupe_key),
  KEY idx_category (category, status),
  KEY idx_needs_location (needs_location, status),
  KEY idx_jdn (jdn)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Sanity checks after running:
--   SHOW COLUMNS FROM jdv_seed_candidates;
--   SELECT status, COUNT(*) FROM jdv_seed_candidates GROUP BY status;
