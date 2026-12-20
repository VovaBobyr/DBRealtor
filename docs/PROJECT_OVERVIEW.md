# DBRealtor project overview

Assessment snapshot: 2026-10-24. This document describes implemented behavior observed in the repository, not planned features.

## Purpose and current scope

DBRealtor collects public listing data from `sreality.cz`, stores current listing state plus price-change events in PostgreSQL, and presents database analytics through a read-only web portal.

The active scraper currently covers **sale flats and sale houses** for five Czech cities: Praha, Brno, Ostrava, Plzeň, and Liberec. Although the schema and UI support `rent`, `land`, and `commercial`, the active default target list does not scrape them. The older Selenium/MySQL scripts cover broader historic experiments but are not connected to the active application.

## Repository map

```text
DBRealtor/
├── AGENTS.md                     Codex operating and safety guidance
├── CLAUDE.md                     monorepo guidance (useful, partly stale)
├── docs/                         current cross-project onboarding docs
├── wiki/                         architecture notes and deployment runbooks
├── DBRealtor/                    active scraper/data subproject
│   ├── src/scraper/              HTTP, pagination, parsing, orchestration
│   ├── src/storage/              ORM, sessions, upsert/reconciliation
│   ├── src/analysis/             reporting and alert queries + CLI
│   ├── src/alerts/               optional SMTP failure notification
│   ├── db/migrations/            Alembic schema history
│   ├── tests/                    44 unit/integration tests
│   ├── scripts/                  deploy, cron, health, backup, migration
│   ├── WebScraper*/ SQL/ ...     legacy Selenium/MySQL implementation
│   └── docker-compose*.yml       local and production PostgreSQL/scraper
└── DBRealtorWeb/                 read-only analytics portal
    ├── backend/src/              FastAPI and read-only ORM
    ├── backend/tests/            23 helper/integration tests
    ├── frontend/src/             React SPA, pages, API hooks, i18n
    ├── nginx/                    development/production reverse proxy
    └── docker-compose*.yml       local and production portal topology
```

Other important context:

- `.claude/` contains local server/backup commands and permissions. It includes operational host details and must not be treated as a portable deployment specification.
- The root workspace file opens both subprojects in VS Code.
- The only workflow file is under `DBRealtor/.github/workflows/`; GitHub Actions does not discover nested workflow directories in this monorepo.

## Component architecture

### 1. Scraper and pipeline

Entry point: `DBRealtor/src/scraper/__main__.py`, which calls `pipeline.main()`.

The default target list is hard-coded in `DBRealtor/src/scraper/pipeline.py` and contains ten search URLs: flats and houses for sale in each of the five cities.

The workflow is:

1. `browser.make_client()` creates one `httpx.AsyncClient` with browser-like headers, a 30-second timeout, redirects enabled, a configurable per-request delay, and retry/backoff for transport errors, HTTP 429, and HTTP 5xx.
2. `paginator.get_all_listing_ids()` fetches each search result page and extracts the Next.js `__NEXT_DATA__` JSON. It finds the `estatesSearch` query, computes page count, and returns source listing IDs.
3. The pipeline completes ID discovery for every target before opening a database scrape-run record.
4. `parser.fetch_listing_detail()` requests each ID through a generic detail URL, follows the canonical redirect, extracts the `estate` query from `__NEXT_DATA__`, and validates the mapped payload with `ListingData`.
5. `repository.upsert_listing()` writes one listing at a time using PostgreSQL `INSERT ... ON CONFLICT (sreality_id) DO UPDATE`. It preserves `first_seen_at`, refreshes `last_seen_at`, reactivates a seen row, and adds a price-history row for the initial non-null price or a later price change.
6. At the end, `mark_inactive()` globally deactivates every currently active listing whose source ID was not in the discovered ID list.
7. The pipeline closes the scrape-run record with counts and errors. Production scheduling invokes the one-shot container from cron through `scripts/run_nightly.sh`.

Requests and database writes are sequential. There is no checkpoint/resume state, distributed lock, or target-scoped reconciliation.

### 2. Data validation and transformation

The parser maps source category numeric values to:

- listing types: `sale`, `rent`;
- property types: `flat`, `house`, `land`, `commercial`.

It extracts title, description, CZK price, usable area, floor, locality, GPS coordinates, canonical URL, images, and the complete source payload. Missing price/area/floor/locality coordinates are allowed. Unknown listing type rejects the record; unknown property type currently defaults to `flat`, which is a data-quality risk.

The full `raw_data` JSON is retained so fields can be reprocessed later. The web's flat-layout filter reads `categorySubCb.name` directly from that JSON.

### 3. PostgreSQL persistence

`DBRealtor` owns the schema. Alembic has one migration, `0001_initial_schema.py`, defining:

| Table | Purpose | Key constraints/indexes |
|---|---|---|
| `listings` | Current state of each source listing | UUID PK; unique `sreality_id` |
| `price_history` | Initial price and subsequent price-change events | UUID PK; FK to listings with cascade delete; index on `listing_id` |
| `scrape_runs` | Start/end status and counters for pipeline runs | UUID PK |

Important semantics:

- `price_history` is an event history, not a daily snapshot table.
- Listing locality, area, and other non-price attributes have only current state; their history is not retained.
- `errors` is JSONB and is populated with an array of error strings, although both ORM copies annotate it as a dictionary.
- There are no indexes supporting the common active/locality/property/time filters beyond the source-ID unique index and `price_history.listing_id`.

The scraper uses async SQLAlchemy sessions that commit at context-manager exit. Alembic uses a separate synchronous psycopg2 DSN.

### 4. Analysis layer

`DBRealtor/src/analysis/` provides a CLI and reusable functions for:

- monthly price events by locality/property type;
- current area/locality statistics;
- recently first-seen active listings;
- new listings since a timestamp;
- price drops computed with `LAG()` over price-history events.

This layer reads the same database. It is separate from, and partly duplicated by, the portal API queries.

### 5. Web API

Entry point: `DBRealtorWeb/backend/src/main.py` (`uvicorn src.main:app`). All implemented application routes are GET-only:

| Route | Implemented result |
|---|---|
| `GET /health` | Process-only `{ "status": "ok" }`; does not query PostgreSQL |
| `GET /api/dashboard/summary` | Active count, active listings first seen in last 24 hours, average active Praha price, latest scrape run |
| `GET /api/trends/price` | Price-history events grouped daily/weekly/monthly according to a 7–730 day window |
| `GET /api/trends/new-per-day` | New listing counts grouped daily/weekly/monthly with locality/type/layout filters |
| `GET /api/trends/new-listings` | Legacy all-listing daily counts for a 7–365 day window |
| `GET /api/listings` | Active listings with pagination, locality/type filters, and sorting |
| `GET /api/alerts` | Active new listings and price-drop events for a requested hour window |

The ORM mirrors the scraper schema and contains no writes. That is an application convention, not a database permission boundary: current examples tell the portal to reuse the scraper database credentials.

### 6. Frontend

The SPA uses React Router and has four pages:

- Dashboard: active/new counters, average Praha price, last-run status, and price chart.
- Trends: city, property, optional flat-layout, and period filters; price and new-listing charts.
- Listings: locality search, pagination, sortable price/area/price-per-m²/first-seen columns, source links.
- Alerts: listings first seen in the last 24 hours and price drops of at least 5%.

TanStack Query supplies caching and refresh behavior. The UI is localized in Czech, English, and Ukrainian. API calls use relative `/api` paths so Vite or Nginx can proxy them.

Actual frontend versions in `package.json` are React 19, TypeScript 6, Vite 8, Tailwind CSS 4, React Router 7, TanStack Query 5, and Recharts 3. Several older docs still state React 18/Tailwind 3.

### 7. Deployment and operations

Production intent is one Linux VPS:

```text
cron -> one-shot scraper container -> PostgreSQL container
                                      ^
browser -> Nginx :80 -> FastAPI ------+
                 └-> static React build
```

- Scraper production Compose owns PostgreSQL and a one-shot `scraper` service.
- Portal production Compose joins the scraper's external Docker network and exposes Nginx on port 80.
- `scripts/run_nightly.sh` is the implemented scheduler; `src/scheduler/` is empty and `SCRAPE_CRON` is unused.
- Logging is structlog pretty output locally or JSON in production.
- Failure information is stored in `scrape_runs.errors`, appended to `logs/failed_runs.log` for pipeline exceptions, and optionally sent over SMTP.
- Backup tooling creates gzip-compressed `pg_dump` files, checks structure/row-count continuity, uploads verified backups to Backblaze B2 using rclone, and rotates local/remote copies.

There are two portal deployment scripts with different behavior. Root `DBRealtorWeb/deploy.sh` is the script identified by monorepo instructions; `DBRealtorWeb/scripts/deploy.sh` appears stale and targets a non-existent `main` branch while omitting the required network variable.

## External integrations

| Integration | Purpose | Configuration |
|---|---|---|
| `sreality.cz` | Search and detail page source | Hard-coded HTTPS targets and headers |
| PostgreSQL 16 | Primary data store | `DATABASE_URL`, `DATABASE_URL_SYNC`, `POSTGRES_*` |
| SMTP | Optional scrape-failure email | `ALERT_EMAIL`, `SMTP_HOST`, `SMTP_PORT`, `SMTP_FROM` |
| Backblaze B2 via rclone | Off-host verified backup storage | Host-level rclone remote named `b2` |
| cron | Nightly scrape/backup scheduling | Host crontab, not application scheduler |

## What is not implemented

- No active scraping of rent, land, commercial, projects, or websites other than `sreality.cz`.
- No user accounts, authentication, authorization, saved searches, or personalized notifications.
- No web write/admin API.
- No active APScheduler job, queue, worker pool, or resumable checkpointing.
- No daily full-market snapshot history; only current listing state and price-change events.
- No frontend automated tests.
- No root-discoverable CI workflow for the monorepo.
