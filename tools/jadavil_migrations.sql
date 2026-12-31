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
-- Migration 2 (below) adds the published tables jdv_events, jdv_places,
-- jdv_people, jdv_event_people, jdv_sources. Migration 3 adds jdv_profiles,
-- migration 4 jdv_engagements, jdv_points_ledger, jdv_event_stats,
-- migration 5 jdv_leaderboard_cache, migration 6 jdv_event_rules, jdv_votes,
-- jdv_flags, migration 7 jdv_admin_log.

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

-- ---------------------------------------------------------------------------
-- Migration 2: published events (what the app reads).
--
-- Candidates are promoted into these tables by the admin op
-- promoteCandidates. People and places are shared rows so filters group
-- consistently (dedupe on wikidata id, else on a normalised key).

CREATE TABLE IF NOT EXISTS jdv_places (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  place_key   CHAR(40)     NOT NULL,          -- sha1 of wikidata id, or of name|country|precision|lat|lng
  name        VARCHAR(255) NOT NULL,
  name_ar     VARCHAR(255) NULL,
  area        VARCHAR(255) NULL,
  country     VARCHAR(128) NULL,
  region      VARCHAR(64)  NULL,
  lat         DECIMAL(9,6) NULL,
  lng         DECIMAL(9,6) NULL,
  `precision` VARCHAR(12)  NOT NULL DEFAULT 'exact',
  wikidata    VARCHAR(16)  NULL,
  created_at  DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at  DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uniq_place_key (place_key),
  KEY idx_country (country),
  KEY idx_region (region)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS jdv_people (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  person_key  CHAR(40)     NOT NULL,          -- sha1 of wikidata id, or of lower(name)
  name        VARCHAR(255) NOT NULL,
  name_ar     VARCHAR(255) NULL,
  description VARCHAR(500) NULL,
  wikidata    VARCHAR(16)  NULL,
  wiki_url    VARCHAR(500) NULL,
  created_at  DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at  DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uniq_person_key (person_key),
  KEY idx_name (name(191))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS jdv_events (
  id                 BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  external_id        VARCHAR(96)  NOT NULL,
  candidate_id       BIGINT UNSIGNED NULL,
  origin             VARCHAR(32)  NOT NULL,
  category           VARCHAR(16)  NOT NULL,
  section            VARCHAR(16)  NOT NULL DEFAULT 'general',
  selected           TINYINT      NOT NULL DEFAULT 0,
  lang               VARCHAR(12)  NOT NULL DEFAULT 'en',
  title              VARCHAR(255) NOT NULL,
  summary            TEXT         NOT NULL,
  details            TEXT         NULL,
  date_year          INT          NULL,
  date_display_year  INT          NULL,
  date_month         TINYINT UNSIGNED NOT NULL,
  date_day           TINYINT UNSIGNED NOT NULL,
  date_precision     VARCHAR(12)  NOT NULL DEFAULT 'day',
  date_calendar      VARCHAR(12)  NOT NULL DEFAULT 'western',
  recurring          TINYINT      NOT NULL DEFAULT 0,
  jdn                INT          NULL,
  hijri_year         INT          NULL,
  hijri_month        TINYINT UNSIGNED NULL,
  hijri_day          TINYINT UNSIGNED NULL,
  place_id           BIGINT UNSIGNED NULL,
  needs_location     TINYINT      NOT NULL DEFAULT 0,
  relevance_baseline DECIMAL(4,3) NOT NULL DEFAULT 0.000,
  relevance_score    DECIMAL(6,3) NOT NULL DEFAULT 0.000,  -- baseline + community (Phase 3/4)
  witness_count      INT UNSIGNED NOT NULL DEFAULT 0,
  status             VARCHAR(12)  NOT NULL DEFAULT 'pending', -- pending | verified | disputed | removed
  created_at         DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at         DATETIME(3)  NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
  PRIMARY KEY (id),
  UNIQUE KEY uniq_external (external_id),
  KEY idx_western_day (section, date_month, date_day),
  KEY idx_hijri_day (section, hijri_month, hijri_day),
  KEY idx_jdn_score (jdn, relevance_score),
  KEY idx_place_jdn (place_id, jdn),
  KEY idx_updated (updated_at, id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS jdv_event_people (
  event_id    BIGINT UNSIGNED NOT NULL,
  person_id   BIGINT UNSIGNED NOT NULL,
  role        VARCHAR(32)  NOT NULL DEFAULT '',   -- '' | subject | ...
  ord         SMALLINT     NOT NULL DEFAULT 0,
  confidence  DECIMAL(4,3) NULL,
  method      VARCHAR(32)  NULL,
  PRIMARY KEY (event_id, person_id, role),
  KEY idx_person (person_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS jdv_sources (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  event_id    BIGINT UNSIGNED NOT NULL,
  ord         SMALLINT     NOT NULL DEFAULT 0,
  kind        VARCHAR(32)  NOT NULL,              -- wikipedia | citation:book | citation:web | ...
  title       VARCHAR(500) NULL,
  url         VARCHAR(1000) NULL,
  revision    VARCHAR(32)  NULL,
  license     VARCHAR(64)  NULL,
  attribution VARCHAR(500) NULL,
  author      VARCHAR(500) NULL,
  publisher   VARCHAR(255) NULL,
  pub_date    VARCHAR(64)  NULL,
  page        VARCHAR(128) NULL,
  isbn        VARCHAR(32)  NULL,
  work        VARCHAR(500) NULL,
  chapter     VARCHAR(500) NULL,
  PRIMARY KEY (id),
  KEY idx_event (event_id, ord)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------------
-- Migration 3: Jadavil profile per signed-in user (Phase 3).
--
-- users / auth_tokens are shared with Lisanish; everything Jadavil keeps
-- about a person lives here, created on first Jadavil sign-in. Points are
-- written by the server only (engagement ops), never by the client.

CREATE TABLE IF NOT EXISTS jdv_profiles (
  user_id             INT UNSIGNED NOT NULL,
  alias               VARCHAR(40)  NULL,                -- public name on the leaderboard
  leaderboard_visible TINYINT      NOT NULL DEFAULT 1,
  points              INT          NOT NULL DEFAULT 0,
  fatimid_access      VARCHAR(12)  NOT NULL DEFAULT 'none',  -- none | pending | approved | rejected
  created_at          DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at          DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (user_id),
  KEY idx_points (leaderboard_visible, points)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------------
-- Migration 4: engagements and points (Phase 3).
--
-- One row per (user, event, kind, ukey). ukey is '' for relevance, verdict
-- and witness (one each per event, editable), the language for a
-- translation, "<jdn>:<precision>" for an alternate date, and the client's
-- id for a comment (so a retried comment lands once).
-- score: relevance 1-5, verdict 1 true / 0 false. body: comment text,
-- testimony, translated title, or the alternate date's note. extra: JSON
-- (sources, the alternate date, the translated summary).

CREATE TABLE IF NOT EXISTS jdv_engagements (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  user_id     INT UNSIGNED NOT NULL,
  event_id    BIGINT UNSIGNED NOT NULL,
  kind        VARCHAR(12)  NOT NULL,    -- relevance | verdict | alt_date | translation | comment | witness
  ukey        VARCHAR(64)  NOT NULL DEFAULT '',
  score       TINYINT      NULL,
  body        TEXT         NULL,
  lang        VARCHAR(16)  NULL,
  alt_jdn     INT          NULL,
  extra       TEXT         NULL,
  status      VARCHAR(12)  NOT NULL DEFAULT 'visible',  -- visible | hidden (moderation, Phase 4)
  created_at  DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at  DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uniq_engagement (user_id, event_id, kind, ukey),
  KEY idx_event_kind (event_id, kind, id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Every award, once per (engagement, reason). Points per day per kind are
-- capped; a capped award is still written, with 0 points, so it is never
-- paid later. jdv_profiles.points is the running total of this table.
CREATE TABLE IF NOT EXISTS jdv_points_ledger (
  id             BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  user_id        INT UNSIGNED NOT NULL,
  kind           VARCHAR(12)  NOT NULL,   -- engagement kind, later also submit / support / clawback
  event_id       BIGINT UNSIGNED NULL,
  engagement_id  BIGINT UNSIGNED NULL,
  reason         VARCHAR(16)  NOT NULL,   -- base | bonus | ...
  points         INT          NOT NULL,
  created_at     DATETIME     NOT NULL,   -- UTC
  PRIMARY KEY (id),
  UNIQUE KEY uniq_award (engagement_id, reason),
  KEY idx_user_day (user_id, kind, created_at),
  KEY idx_created (created_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Per-event counters, recomputed on every engagement (Phase 4 thresholds
-- read these).
CREATE TABLE IF NOT EXISTS jdv_event_stats (
  event_id         BIGINT UNSIGNED NOT NULL,
  relevance_votes  INT UNSIGNED NOT NULL DEFAULT 0,
  relevance_sum    INT UNSIGNED NOT NULL DEFAULT 0,
  verdict_true     INT UNSIGNED NOT NULL DEFAULT 0,
  verdict_false    INT UNSIGNED NOT NULL DEFAULT 0,
  alt_dates        INT UNSIGNED NOT NULL DEFAULT 0,
  translations     INT UNSIGNED NOT NULL DEFAULT 0,
  comments         INT UNSIGNED NOT NULL DEFAULT 0,
  witnesses        INT UNSIGNED NOT NULL DEFAULT 0,
  PRIMARY KEY (event_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------------
-- Migration 5: leaderboard cache (Phase 3). One row per (period, kind):
-- the top list as JSON, recomputed when older than $JADAVIL_LEADERBOARD_TTL
-- or when a new week / month starts (window_start changes).

CREATE TABLE IF NOT EXISTS jdv_leaderboard_cache (
  period        VARCHAR(8)   NOT NULL,   -- week | month | all
  kind          VARCHAR(16)  NOT NULL,   -- all | verifiers | translators | witnesses | discussion | supporters
  window_start  VARCHAR(19)  NOT NULL DEFAULT '',
  computed_at   DATETIME     NOT NULL,   -- UTC
  payload       MEDIUMTEXT   NOT NULL,
  PRIMARY KEY (period, kind)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------------
-- Migration 6: self-regulation (Phase 4, rules in admin/_jadavil_rules.php).

-- Per event: the status it was published with, an admin override, the
-- weighted verdict totals, and what readers see (the promoted translation
-- per language, the other dates that passed), as JSON.
CREATE TABLE IF NOT EXISTS jdv_event_rules (
  event_id         BIGINT UNSIGNED NOT NULL,
  base_status      VARCHAR(12)  NOT NULL,
  override_status  VARCHAR(12)  NULL,
  override_by      VARCHAR(32)  NULL,
  override_note    VARCHAR(500) NULL,
  override_at      DATETIME     NULL,
  true_weight      DECIMAL(10,3) NOT NULL DEFAULT 0,
  false_weight     DECIMAL(10,3) NOT NULL DEFAULT 0,
  translations     TEXT         NULL,
  alt_dates        TEXT         NULL,
  computed_at      DATETIME     NULL,
  PRIMARY KEY (event_id),
  KEY idx_override (override_status)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Agreeing with someone else's translation or other date.
CREATE TABLE IF NOT EXISTS jdv_votes (
  user_id        INT UNSIGNED NOT NULL,
  engagement_id  BIGINT UNSIGNED NOT NULL,
  value          TINYINT      NOT NULL DEFAULT 1,   -- 1 agree, 0 withdrawn
  created_at     DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (user_id, engagement_id),
  KEY idx_engagement (engagement_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Reports on comments and testimonies. cleared = 1 once an admin restored it.
CREATE TABLE IF NOT EXISTS jdv_flags (
  user_id        INT UNSIGNED NOT NULL,
  engagement_id  BIGINT UNSIGNED NOT NULL,
  reason         VARCHAR(12)  NOT NULL,
  cleared        TINYINT      NOT NULL DEFAULT 0,
  created_at     DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (user_id, engagement_id),
  KEY idx_engagement (engagement_id, cleared)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------------
-- Migration 7: admin audit log (Phase 4 admin pages, horizons/admin/jadavil*.php).

CREATE TABLE IF NOT EXISTS jdv_admin_log (
  id      BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  actor   VARCHAR(32)  NOT NULL,     -- the Basic-auth user
  action  VARCHAR(48)  NOT NULL,     -- candidates.publish, event.override, reader.reverse, ...
  target  VARCHAR(64)  NOT NULL,
  detail  TEXT         NULL,         -- JSON
  at      DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  KEY idx_at (at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------------
-- Migration 8: readers' event submissions and support purchases (Phase 6).

-- One row per submitted event. The event itself waits in
-- jdv_seed_candidates (origin 'reader'); this row links it to its author,
-- makes the submit idempotent (client_id) and guards the points.
CREATE TABLE IF NOT EXISTS jdv_submissions (
  id             BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  user_id        INT UNSIGNED NOT NULL,
  client_id      VARCHAR(64)  NOT NULL,
  candidate_id   BIGINT UNSIGNED NOT NULL,
  note           VARCHAR(500) NULL,       -- admin's reason, shown to the author
  paid_submit    TINYINT      NOT NULL DEFAULT 0,
  paid_approved  TINYINT      NOT NULL DEFAULT 0,
  created_at     DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uniq_client (user_id, client_id),
  UNIQUE KEY uniq_candidate (candidate_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Support purchases. order_id is the store's order (or the mock's), so a
-- retried purchase never pays twice.
CREATE TABLE IF NOT EXISTS jdv_support (
  id            BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  user_id       INT UNSIGNED NOT NULL,
  tier          VARCHAR(32)  NOT NULL,
  provider      VARCHAR(16)  NOT NULL,    -- mock | play | apple
  order_id      VARCHAR(128) NOT NULL,
  amount_cents  INT          NOT NULL,
  currency      CHAR(3)      NOT NULL DEFAULT 'USD',
  points        INT          NOT NULL,
  created_at    DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uniq_order (provider, order_id),
  KEY idx_user (user_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------------
-- Migration 9: gated Fatimi history section (Phase 8).
--
-- One access request per reader. The ITS ID and Jamea TR number are stored
-- only here, encrypted (AES-256-GCM, key $JADAVIL_ACCESS_KEY in db_config.php,
-- bound to the user and the field); its_hash is a keyed HMAC so an editor can
-- see one ITS ID used by two accounts without decrypting. A rejected,
-- revoked or withdrawn request has its numbers wiped. No API op ever returns
-- them; only horizons/admin/jadavil_access.php decrypts them.
-- jdv_profiles.fatimid_access mirrors status (none when there is no row).
CREATE TABLE IF NOT EXISTS jdv_access_requests (
  id            BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  user_id       INT UNSIGNED NOT NULL,
  status        VARCHAR(12)  NOT NULL DEFAULT 'pending',  -- pending | approved | rejected | revoked | withdrawn
  its_enc       VARCHAR(255) NULL,
  its_hash      CHAR(64)     NULL,
  alumnus       TINYINT      NOT NULL DEFAULT 0,
  tr_enc        VARCHAR(255) NULL,
  note          VARCHAR(500) NULL,       -- the reader's note to the editor
  admin_note    VARCHAR(500) NULL,       -- the editor's reason, shown to the reader
  reviewed_by   VARCHAR(128) NULL,
  reviewed_at   DATETIME     NULL,
  submitted_at  DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  created_at    DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uniq_user (user_id),
  KEY idx_status (status, submitted_at),
  KEY idx_its (its_hash)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------------
-- Migration 10: Google Play Billing (Phase 9).
--
-- One row per Play purchase token we paid points for (support_id ->
-- jdv_support, provider 'play'). token_hash makes a token pay once.
CREATE TABLE IF NOT EXISTS jdv_play_purchases (
  id             BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  support_id     BIGINT UNSIGNED NOT NULL,
  user_id        INT UNSIGNED NOT NULL,
  token_hash     CHAR(64)     NOT NULL,
  purchase_token VARCHAR(1024) NOT NULL,
  product_id     VARCHAR(64)  NOT NULL,
  purchase_type  TINYINT      NULL,       -- null = real, 0 = test, 1 = promo
  created_at     DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uniq_token (token_hash),
  UNIQUE KEY uniq_support (support_id),
  KEY idx_user (user_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Refunded / charged-back purchases whose points were taken back (once each).
CREATE TABLE IF NOT EXISTS jdv_support_refunds (
  support_id     BIGINT UNSIGNED NOT NULL,
  voided_reason  INT          NULL,       -- Play voidedReason (0 other, 1 remorse, 2 not received, 3 defective, 4 accidental, 5 fraud, 6 friendly fraud, 7 chargeback)
  created_at     DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (support_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------------
-- Migration 11: guest accounts ("Continue as a guest", no Google needed).
--
-- A guest is an ordinary users row (no provider subject) plus this row. The
-- app keeps a random secret on the device and signs in with it again; only
-- its SHA-256 is stored. Linking Google / Apple later fills the users row's
-- subject and sets linked_at: the reader keeps their points, and the device
-- secret stops working. ip_hash (keyed with the API key) only rate-limits
-- new guests.
CREATE TABLE IF NOT EXISTS jdv_guests (
  user_id     INT UNSIGNED NOT NULL,
  secret_hash CHAR(64)     NOT NULL,
  ip_hash     CHAR(64)     NOT NULL,
  created_at  DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  linked_at   DATETIME     NULL,
  PRIMARY KEY (user_id),
  UNIQUE KEY uniq_secret (secret_hash),
  KEY idx_ip (ip_hash, created_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------------
-- Migration 12: published events are verified until readers say "not true".
-- Events still "pending" from before become verified, except where an editor
-- set pending as an override. updated_at is kept, so phones are not made to
-- re-download every event (their cached days refresh within 12 hours).
UPDATE jdv_events e LEFT JOIN jdv_event_rules r ON r.event_id = e.id
   SET e.status = 'verified', e.updated_at = e.updated_at
 WHERE e.status = 'pending' AND (r.override_status IS NULL OR r.override_status <> 'pending');
UPDATE jdv_event_rules SET base_status = 'verified' WHERE base_status = 'pending';

-- ---------------------------------------------------------------------------
-- Migration 13: readers' corrections, editors' decisions, chronology threads,
-- editors' point grants.
--
-- A correction (engagement kind 'correction', or an older 'alt_date') that
-- passes is written into the event's own columns, so every op (today,
-- range, search) follows it. jdv_event_corrections keeps what the event
-- said before (original) and what is applied now, so a correction that
-- stops passing, or an editor's rejection, puts the original back.
CREATE TABLE IF NOT EXISTS jdv_event_corrections (
  event_id     BIGINT UNSIGNED NOT NULL,
  original     TEXT         NULL,    -- JSON: the event's columns before any correction
  applied      TEXT         NULL,    -- JSON: {field: {key, value, sources, support, by_admin, place_id?}}
  computed_at  DATETIME     NULL,
  PRIMARY KEY (event_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- An editor's word on one proposal (correction, other date, story link):
-- accept applies it whatever its support, reject keeps it out.
CREATE TABLE IF NOT EXISTS jdv_decisions (
  engagement_id BIGINT UNSIGNED NOT NULL,
  decision      VARCHAR(8)   NOT NULL,   -- accept | reject
  actor         VARCHAR(32)  NOT NULL,
  note          VARCHAR(500) NULL,
  decided_at    DATETIME(3)  NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  PRIMARY KEY (engagement_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Topics: the Wikipedia pages an event links to (a battle, a dynasty, a
-- war), not its people or places. Events sharing a topic form a thread.
CREATE TABLE IF NOT EXISTS jdv_topics (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  topic_key   CHAR(40)     NOT NULL,     -- sha1 of the wikidata id, else of the lower-case title
  wikidata    VARCHAR(16)  NULL,
  title       VARCHAR(255) NOT NULL,
  description VARCHAR(500) NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uniq_topic_key (topic_key)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS jdv_event_topics (
  event_id    BIGINT UNSIGNED NOT NULL,
  topic_id    BIGINT UNSIGNED NOT NULL,
  PRIMARY KEY (event_id, topic_id),
  KEY idx_topic (topic_id, event_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Story links readers made ("part of the same story") that passed, or that
-- an editor accepted. a_id < b_id. Rebuilt for a pair whenever its
-- proposals, votes or decisions change.
CREATE TABLE IF NOT EXISTS jdv_event_links (
  a_id        BIGINT UNSIGNED NOT NULL,
  b_id        BIGINT UNSIGNED NOT NULL,
  support     DECIMAL(10,3) NOT NULL DEFAULT 0,
  by_admin    TINYINT      NOT NULL DEFAULT 0,
  PRIMARY KEY (a_id, b_id),
  KEY idx_b (b_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Points an editor gives a reader for data they contributed (a book, a
-- sheet, a list). The ledger row is kind 'grant', reason 'grant:<id>'.
CREATE TABLE IF NOT EXISTS jdv_grants (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  user_id     INT UNSIGNED NOT NULL,
  points      INT          NOT NULL,
  note        VARCHAR(500) NOT NULL,     -- shown to the reader
  actor       VARCHAR(32)  NOT NULL,
  created_at  DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  KEY idx_user (user_id, id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------------
-- Migration 14: source threads.
--
-- Events from the same book (sources of kind 'book': the Horizons jadwal's
-- Uyun al-Akhbar, a Risalah Ramadaniyya, ...) or the same parsed document
-- (kind 'document') form a chronology thread, like a shared topic. Built
-- from jdv_sources on promote and by rebuildTopics. Wikipedia rows have
-- neither kind, so this is mostly the Fatimi section's chronology.

CREATE TABLE IF NOT EXISTS jdv_source_threads (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  source_key  CHAR(40)     NOT NULL,          -- sha1 of kind + normalised work / title
  title       VARCHAR(500) NOT NULL,          -- the work's name as shown (English when known)
  original    VARCHAR(500) NULL,              -- the title as written (Arabic), when different
  author      VARCHAR(500) NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uniq_source_key (source_key)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS jdv_event_source_threads (
  event_id    BIGINT UNSIGNED NOT NULL,
  thread_id   BIGINT UNSIGNED NOT NULL,
  PRIMARY KEY (event_id, thread_id),
  KEY idx_thread (thread_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------------
-- Migration 15: seeded translations.
--
-- A translation sent by the seed tools (op submitTranslations), one per
-- event and language: the Fatimi section in English. Readers see it unless
-- readers promoted their own in that language. source_sha = sha1 of the
-- original title + "\n" + summary it was made from; it is not shown once
-- those change.

CREATE TABLE IF NOT EXISTS jdv_event_translations (
  event_id      BIGINT UNSIGNED NOT NULL,
  lang          VARCHAR(16)  NOT NULL,
  title         VARCHAR(300) NOT NULL,
  summary       TEXT         NULL,           -- null when the title says it all
  source_sha    CHAR(40)     NOT NULL,
  submitted_by  VARCHAR(32)  NOT NULL,
  updated_at    DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (event_id, lang)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Sanity checks after running:
--   SHOW COLUMNS FROM jdv_seed_candidates;
--   SELECT status, COUNT(*) FROM jdv_seed_candidates GROUP BY status;
--   SELECT status, category, COUNT(*) FROM jdv_events GROUP BY status, category;
