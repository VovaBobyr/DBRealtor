# DBRealtor technical assessment

Assessment date: 2026-10-24. Findings are classified as **confirmed** when the behavior follows directly from source/configuration or a check was executed. **Risk** means plausible impact that still needs runtime verification.

## Executive assessment

The repository has a coherent modern replacement for its legacy Selenium/MySQL scraper and a functional read-only analytics UI. The active code is modest, understandable, and has useful parser/storage/query tests plus solid backup verification. It is not yet a production-hardened market-history system: partial-run reconciliation can corrupt active state, test isolation is unsafe, the trend model does not represent inventory over time, the portal's read-only boundary is not enforced by PostgreSQL, CI is effectively absent, and local/production documentation has drifted.

## Discovery and implementation status

- Git branch: `master`, aligned with `origin/master` at `25b50e2` during assessment.
- Other branches: local `backup-verify-rotation`, worktree branch `claude/objective-pare-d822cb`, local/remote `fix/trends-initial-load-spike`.
- Existing working tree was already dirty. Modified/deleted/untracked user files were preserved; onboarding edits are limited to root `AGENTS.md` and `docs/`.
- 183 tracked files: 59 Python, 19 TypeScript/TSX, 13 shell, and 32 Markdown files.
- Current application: scraper, PostgreSQL schema/repository, analysis CLI, FastAPI API, React SPA, Nginx, cron/deploy/backup tooling.
- Legacy application: Selenium/MySQL scripts, historic SQL, Vagrant setup, captured HTML/log material. It is not imported by active code.
- One Alembic revision exists. Data migration from the old MySQL-era system remains described as unfinished in project history.

## Critical findings

### C1. Partial database-writing scrapes globally deactivate valid listings — confirmed

Evidence: `DBRealtor/src/scraper/pipeline.py:97-100`, `:176-179`, `:232-249`, and `DBRealtor/src/storage/repository.py:137-157`.

`--url` and `--limit` reduce the collected source-ID set, but every non-dry-run still calls global `mark_inactive(active_sreality_ids=all_ids)`. A developer following the CLI help and running a limited test without `--dry-run` can mark almost every other active row inactive. A full default scrape also globally deactivates active rows outside the implemented sale-flat/sale-house targets, including migrated rent/land/commercial records.

Recommendation: make reconciliation target-scoped, store target/run membership, reject partial write runs by default, and add a required explicit reconciliation flag plus regression tests.

### C2. Scraper integration tests can erase a configured database — confirmed

Evidence: `DBRealtor/tests/storage/test_repository.py:22-32` and `DBRealtor/tests/analysis/test_queries.py:22-38`.

Fixtures load `.env`, connect to its `DATABASE_URL`, and execute `TRUNCATE listings, price_history, scrape_runs CASCADE` before each test. There is no hostname/database-name safeguard. Running the documented full `pytest tests/` command while `.env` points to valuable data causes destructive loss.

Recommendation: create an isolated test container/database automatically, require a recognizable test database name, refuse non-local/non-test hosts, and use transactional fixtures or temporary schemas.

## High-severity findings

### H1. Portal read-only behavior is not enforced at the database boundary — confirmed

Evidence: `DBRealtorWeb/.env.example`, `DBRealtorWeb/README.md:18`, and `DBRealtorWeb/backend/src/database.py`.

The application has only GET routes and performs no ORM writes, but documentation/configuration reuses the scraper's database credentials. A backend compromise or future code defect therefore has owner-level write capability.

Recommendation: create a dedicated PostgreSQL login with only `CONNECT`, schema `USAGE`, and table/view `SELECT`; set default transaction read-only and use that DSN only in the portal.

### H2. “Price trend” is not a historical market/inventory trend — confirmed

Evidence: `DBRealtor/src/storage/repository.py:114-131` and `DBRealtorWeb/backend/src/routers/trends.py:63-84`.

`price_history` receives rows only when a listing is inserted or its price changes. The portal averages those events in each period and joins them to the listing's **current** area/locality. Stable listings are absent from later periods, so chart values are change-event averages rather than the average price of the market inventory at each date. Historic non-price attributes are also lost.

Recommendation: define the desired metric, add daily listing snapshots or effective-dated state, backfill where possible, and label current event-based charts accurately until then.

### H3. Fresh portal Compose setup has no schema initialization — confirmed

Evidence: `DBRealtorWeb/docker-compose.yml` and `DBRealtorWeb/README.md:15-26`.

The web Compose file creates its own PostgreSQL volume and starts the backend after health, but no migration service or mounted initialization exists. A fresh quick start reaches a healthy PostgreSQL server with no `listings`, `price_history`, or `scrape_runs` tables, so database-backed routes fail.

Recommendation: share the scraper development database or add an explicit, safe migration/init profile owned by the scraper project. Update the quick start.

### H4. No active CI protects the monorepo — confirmed

Evidence: workflow location `DBRealtor/.github/workflows/test.yml`; root `.github/workflows/` is absent.

GitHub only loads workflows from the repository root. The nested workflow will not run after the two projects were combined. It also covers only scraper tests, not the web backend, frontend lint/build, migration checks, or secret scanning.

Recommendation: move/create root workflows with isolated PostgreSQL, safe DSNs, Python checks, backend tests, frontend lint/build, and dependency/security checks.

### H5. Portal HTTP deployment has no authentication or TLS configuration — confirmed configuration, impact depends on intended exposure

Evidence: `DBRealtorWeb/nginx/nginx.prod.conf`, `DBRealtorWeb/docker-compose.prod.yml`, and `DBRealtorWeb/backend/src/main.py`.

Nginx publishes port 80, and no application authentication, TLS termination, access control, rate limiting, or security headers are configured. The data originates publicly, but scrape/run operational data and unrestricted analytical queries become public if the host is Internet-accessible.

Recommendation: clarify audience; add HTTPS (at Nginx or an upstream proxy), authentication/network restriction if private, rate limiting, and standard response headers.

### H6. Portal trend integration tests target an obsolete contract — confirmed

Evidence: `DBRealtorWeb/backend/tests/test_routers.py:55-119` versus `DBRealtorWeb/backend/src/routers/trends.py:35-40`.

Tests send `months`, expect `month`, and assert `months` validation. The API now accepts `days` and returns `period`. Unknown query parameters are ignored by FastAPI, so several validation tests should return 200 rather than the expected 422.

Recommendation: update contract tests and add OpenAPI/response contract coverage shared with frontend types.

## Medium-severity findings

### M1. Run observability starts too late and treats partial parse failure as success — confirmed

ID discovery for all targets occurs before `open_scrape_run()`. Pagination/network failure therefore creates no run record, failed-run log, or email. Detail parse failures are stored as errors but the run closes with `success`, and health considers it healthy. Evidence: `pipeline.py:77-100`, `:124-209`, `scripts/healthcheck.py:54-65`.

Open the run before network work, record per-target stages/counts, define degraded/partial status, and make health thresholds check errors and expected volume.

### M2. SMTP alert failure can mask the scraper failure — confirmed

`send_failure_alert()` is synchronous and unguarded inside the pipeline exception handler (`pipeline.py:198-208`). Connection/authentication failure can replace the original exception and prevent the run from being marked failed.

Wrap notification independently, use timeouts/TLS/auth configuration, preserve the primary exception, and avoid blocking the event loop.

### M3. No whole-run concurrency control — confirmed design risk

The listing upsert is conflict-safe, but concurrent complete/partial pipelines can race during global inactive reconciliation, and price-history detection performs a pre-read without a uniqueness guard. The concurrency test asserts one listing row only and does not verify price-history correctness.

Use a PostgreSQL advisory lock or scheduler-level singleton, make reconciliation transactional/scoped, and add concurrent price-history tests/constraints.

### M4. Query scalability is limited — confirmed

- Sorting listings by price/m² fetches every active row and sorts in Python (`routers/listings.py:91-101`).
- `/api/alerts` returns unbounded result sets.
- Frequent filters/grouping use `is_active`, locality `ILIKE`, property/listing type, and time columns without supporting indexes.
- Price-drop queries rank the entire history before applying the time filter.

Move computed sorting into SQL, paginate alerts, inspect `EXPLAIN ANALYZE`, and add measured composite/time/trigram indexes through Alembic.

### M5. Source validation permits silent misclassification — confirmed

Unknown source property categories default to `flat` (`parser.py:92-94`), while `ListingData` uses unrestricted strings rather than literals/enums. Price, area, coordinate, image, and URL constraints are minimal.

Reject/quarantine unknown categories and use stricter Pydantic field constraints with fixture-based schema-drift tests.

### M6. Dependency and container build reproducibility is weak — confirmed with one unverified build risk

Python dependencies use open-ended lower bounds and have no lock file. Production Dockerfiles install development extras. The scraper Dockerfile runs `pip install .` after copying only `pyproject.toml`, before its explicitly packaged `src/` exists; Docker was unavailable, so the predicted build failure was not runtime-confirmed. The backend repeats install-before-source with editable packaging.

Use lock/constraint files, multi-stage/non-editable production installs, copy package sources before installation, run as non-root in the scraper image, and validate images in CI.

### M7. Configuration surface and documentation have drifted — confirmed

- `SEARCH_CITIES`, `SCRAPE_CRON`, and `SCRAPE_USER_AGENT` are in `.env.example` but unused.
- `src/scheduler/` is empty; cron is the actual scheduler.
- Playwright, parsel, and APScheduler are unused dependencies.
- Docs cite React 18/Tailwind 3 and non-existent alert routes; actual versions/routes differ.
- Portal has two conflicting deploy scripts; `scripts/deploy.sh` pulls `main` (remote uses `master`) and does not supply required `SCRAPER_NETWORK`.
- Root `CLAUDE.md` and wiki files already had user modifications and were deliberately not rewritten.

Choose one configuration/deployment path, remove unused dependencies/settings, and update canonical docs.

### M8. Health checks are shallow — confirmed

`GET /health` returns success without testing PostgreSQL. The root portal deploy script does not fail after exhausting all health retries. Compose defines no portal health checks.

Provide liveness and database readiness endpoints, add Compose health checks, and make deployment fail decisively.

### M9. Backup confidentiality and restore assurance need explicit policy — risk

Backup verification is a strong point: it checks gzip integrity, dump completion, required tables, absolute row floor, and continuity before upload/rotation. However dumps are gzip-compressed rather than encrypted in repository scripts, and routine automated restore drills are not implemented.

Confirm B2 encryption/key policy and host permissions; add periodic restore tests to an isolated database with checksums and recovery-time documentation.

## Low-severity and maintainability findings

- Black check reports 14 files, isort reports `src/analysis/__main__.py`, and mypy reports two `repository.py` typing errors. These are confirmed quality-gate failures, not observed runtime failures.
- `images` is annotated as a dictionary in ORM models but populated with a list; `ScrapeRun.errors` is annotated as a dictionary but populated with a list.
- Analysis SQL is duplicated between the scraper CLI and portal, increasing semantic drift.
- Frontend has no automated component/e2e/accessibility tests.
- API/frontend display choices are partly hard-coded (five localities, Praha average, fixed alert window/threshold).
- Legacy executable scripts contain committed credential-like assignments. Their validity is unknown; they should be treated as exposed, removed from executable code, and any once-real credentials rotated. A lightweight tracked-text scan found no recognizable private-key or common cloud/API-token signatures, but this was not a full Git-history secret audit.
- Old setup documents contain unsafe obsolete defaults and should be clearly labeled archival.

## Verification performed

No dependencies were installed, no external requests were made, no services were started, and no database was contacted or modified.

| Check | Result |
|---|---|
| Git status/branches/recent history | Inspected; existing dirty state preserved |
| Complete tracked-file inventory | Inspected (183 files) |
| Scraper parser+paginator tests | 25 passed; pytest cache warning due sandbox permissions |
| Backend trend helper tests | 5 passed; pytest cache warning due sandbox permissions |
| Frontend ESLint | Passed |
| Black check | Failed: 14 files would change |
| isort check | Failed: one file |
| mypy `src` | Failed: two errors in `storage/repository.py` |
| TypeScript stage | Completed as part of build attempt |
| Vite production bundle | Environment-blocked: native Tailwind/Rolldown module load/spawn error |
| Docker/Compose validation | Not run; Docker unavailable |
| Database integration tests | Not run; destructive/unknown DSN risk |
| Live scrape | Not run by rule |

## Security posture summary

Positive controls:

- `.env` and common secret files are ignored; tracked environment files are examples.
- SQL parameters are bound in active analytical queries; dynamic SQL fragments are selected from internal constants.
- React escapes rendered text and external links use `noopener noreferrer`.
- Portal routes are GET-only in current source.
- Production PostgreSQL is not host-published by scraper Compose.
- Backup upload is gated on content verification.

Priority gaps:

- Enforce portal read-only access with a separate DB role.
- Isolate destructive tests and partial scrape reconciliation.
- Add TLS/access policy/rate limiting.
- Rotate/remove legacy embedded credentials and run Git-history secret scanning.
- Lock dependencies and automate security/update checks.
- Add database-aware readiness and operational alerting.

## Open questions for the owner

1. Should the active collection scope remain only sale flats/houses in five cities, or should rent/land/commercial/projects and other locations be restored?
2. Is the intended trend metric price-change events, active inventory as-of each day, or closed-transaction-like market statistics?
3. Is the portal public, private to one person/team, or intended for future users? This decides authentication and network controls.
4. Does production currently use root `DBRealtorWeb/deploy.sh`, and should the duplicate script be removed?
5. Has the legacy MySQL data been fully migrated, and which old directories/files must be retained for audit/history?
6. Are legacy hard-coded database credentials known to be obsolete and rotated?
7. What are the scrape completeness/error thresholds that should turn a run from `success` into `degraded` or `failed`?
8. What recovery objectives and retention/encryption requirements apply to local and B2 backups?
