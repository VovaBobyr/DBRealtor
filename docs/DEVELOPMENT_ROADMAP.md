# DBRealtor development roadmap

This roadmap prioritizes data safety and trustworthy analytics over feature expansion. Items are based on the 2026-10-24 repository assessment.

## Priority 0 — protect data and restore trustworthy delivery

### 1. Make scrape reconciliation safe

Outcome: partial/debug runs cannot deactivate unrelated listings, and full runs reconcile only the scope successfully observed.

- Model a scrape target/scope (site, transaction type, property type, locality).
- Associate discovered IDs and reconciliation with that scope.
- Reject database-writing `--url`/`--limit` runs unless an explicit safe mode is implemented.
- Do not mark a scope inactive if pagination was incomplete or below a volume threshold.
- Deduplicate IDs and report counts per target.
- Add tests for partial targets, empty/failed pagination, target overlap, and concurrent runs.
- Add a singleton/advisory lock for the full pipeline.

Acceptance criteria: a limited run cannot alter rows outside its scope; simulated source/pagination failure performs no false deactivation.

### 2. Isolate all database tests

Outcome: `pytest` cannot truncate a non-test database.

- Provision PostgreSQL per test job (Testcontainers or Compose).
- Require a database name suffix such as `_test` and reject remote/non-loopback hosts by default.
- Apply Alembic automatically.
- Prefer per-test transactions or temporary schemas over global truncation.
- Split unit and integration markers/commands.
- Add prominent failure messages and CI-only credentials.

Acceptance criteria: tests abort before any SQL if the DSN does not pass explicit test-safety checks.

### 3. Re-establish root CI and green quality gates

Outcome: every pull request validates both applications reproducibly.

- Move workflow configuration to root `.github/workflows/`.
- Run scraper unit and isolated integration tests on Python 3.12/3.13.
- Update the portal `days`/`period` contract tests and run them against migrated PostgreSQL.
- Run Black, isort, mypy/pyright, frontend lint, TypeScript, and production builds.
- Build both Docker images and validate Compose configuration.
- Add migration upgrade smoke test and secret/dependency scanning.
- Fix the current 14 Black changes, one isort issue, and two mypy errors in a dedicated change.

Acceptance criteria: one documented root CI workflow passes on a clean clone without using external or persistent databases.

## Priority 1 — enforce architecture and data correctness

### 4. Enforce read-only portal and production transport security

Outcome: the portal cannot mutate scraper data and has an explicit exposure policy.

- Create/migrate a PostgreSQL `dbrealtor_reader` role with SELECT-only grants and default read-only transactions.
- Give the portal only that DSN.
- Add database readiness separate from liveness.
- Decide public/private access; implement TLS and authentication or network restriction accordingly.
- Add Nginx security headers, request limits, API timeouts, and basic rate limiting.

Acceptance criteria: write attempts from portal credentials fail at PostgreSQL, HTTPS is the documented entry point, and readiness fails when DB access fails.

### 5. Define and implement a truthful historical data model

Outcome: charts answer a documented market question accurately.

- Decide whether the required view is active inventory as-of date, listing state history, price-event analytics, or all three.
- Add effective-dated listing snapshots/events through Alembic.
- Preserve changing price, area, locality, state, and source category where needed.
- Rework trend queries and labels; document backfill limits.
- Add metric-level fixtures with known expected series.

Acceptance criteria: each chart documents its population, time semantics, aggregation, timezone, and known bias; tests prove those semantics.

## Priority 2 — reliability and operability

### 6. Improve scrape-run lifecycle and recovery

- Open the run before pagination and record phases/targets.
- Add `degraded`/`cancelled` states and expected-volume/error thresholds.
- Preserve original failures when file logging or SMTP fails.
- Add SMTP TLS/auth/timeouts or use a monitored notification provider.
- Add checkpoint/resume or idempotent target retry.
- Emit metrics for duration, pages, request retries/429s, parse failures, new/changed/inactive counts.
- Alert on missing/stale/degraded runs and abnormal volume.

### 7. Fix local and production packaging/deployment

- Make one documented local topology with one PostgreSQL service and schema initialization.
- Resolve both install-before-source Dockerfiles; remove dev extras from runtime images and run both containers as non-root.
- Lock Python dependencies and define supported Node/Python versions.
- Consolidate portal deployment to one script on `master` with deterministic Docker network configuration.
- Make deployment health failure fatal and add rollback guidance.
- Add HTTPS/topology configuration outside ad hoc host steps.

### 8. Tune database access from measured plans

- Capture baseline volumes and `EXPLAIN (ANALYZE, BUFFERS)` for each endpoint.
- Move price-per-m² sort into SQL.
- Paginate/cap alerts and add deterministic tie-break sorting.
- Add measured indexes for active/type/locality/time and price-history access.
- Consider trigram or normalized locality columns instead of leading-wildcard `ILIKE`.
- Add query timeouts and slow-query monitoring.

## Priority 3 — maintainability and supported scope

### 9. Consolidate configuration and code ownership

- Generate search targets from validated configuration or remove unused variables.
- Remove Playwright/parsel/APScheduler if no approved use remains.
- Share analytical query/service logic or contract tests between CLI and API.
- Replace duplicated schema definitions where practical while keeping scraper migration ownership explicit.
- Tighten Pydantic validation and quarantine unknown source categories.
- Add a source-payload schema-change alarm.

### 10. Test the user-facing application

- Add frontend unit tests for formatting, filters, states, and i18n.
- Add API mocking/contract fixtures.
- Add a small Playwright (test framework, not scraper) smoke suite for navigation and key charts.
- Add accessibility and responsive-layout checks.
- Verify API error, empty, loading, and stale-data experiences.

### 11. Archive legacy material and reconcile documentation

- Confirm the migration/retention requirement with the owner.
- Rotate any legacy embedded credentials, then move old Selenium/MySQL/Vagrant code into a clearly marked archive or Git tag.
- Remove generated/captured artifacts that do not need version control.
- Select root `docs/` as canonical; update or link older wiki/subproject pages.
- Keep `AGENTS.md` concise and update it whenever safety-critical commands change.

## Later feature work (after data correctness)

Only after priorities 0–2 are complete:

- Expand approved targets (rent, land, commercial, projects, locations).
- Add saved filters and user notifications if there is an authenticated user model.
- Add map/geospatial analysis after coordinate quality is measured.
- Add additional source websites only behind a common source adapter, normalized schema, source-specific rate limits, and legal/terms review.

## Top five next tasks

1. Fix scope-aware inactive reconciliation and forbid unsafe partial writes.
2. Make database tests disposable and impossible to point at valuable data.
3. Restore root CI and update stale portal contract tests.
4. Create a database-enforced read-only portal role plus real readiness checks.
5. Decide the historical metric and redesign trend storage/queries accordingly.
