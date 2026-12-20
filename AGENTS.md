# DBRealtor agent guide

## Project at a glance

DBRealtor is a monorepo for collecting and viewing public real-estate listings from `sreality.cz`:

```text
sreality.cz -> async Python scraper -> PostgreSQL <- FastAPI <- React/Vite
```

- `DBRealtor/` is the active Python scraper, persistence layer, analysis CLI, Alembic schema owner, and production operations tooling.
- `DBRealtorWeb/` is a read-only FastAPI API and React analytics portal over the scraper database.
- `wiki/` and the two subproject `CLAUDE.md` files contain useful history, but some stack/API details are stale. Prefer source code and the root `docs/` onboarding documents.
- `DBRealtor/WebScraper/`, `DBRealtor/WebScraperv2/`, old SQL, Vagrant, and MySQL material are legacy references, not the active runtime.

See `docs/PROJECT_OVERVIEW.md`, `docs/DEVELOPMENT_SETUP.md`, and `docs/TECHNICAL_ASSESSMENT.md` for the verified architecture and current risks.

## Stack and conventions

- Scraper/backend: Python 3.12+, async SQLAlchemy 2, asyncpg, Pydantic 2, httpx, pytest.
- Database: PostgreSQL 16; only `DBRealtor/db/migrations/` may define schema changes.
- Web: FastAPI; React 19, TypeScript strict, Vite 8, Tailwind CSS 4, TanStack Query, Recharts, Nginx.
- Operations: Docker Compose, cron shell scripts, structured logging, PostgreSQL backups, optional SMTP failure alerts.
- Python: type hints on public APIs, Black (88 columns), isort, pytest. Keep I/O async.
- Frontend: no `any`; API access belongs in `frontend/src/api/`; keep response types aligned with Pydantic models.
- Preserve the portal's read-only design. Do not add write endpoints or ORM commits.

## Safety rules

- Never run a live scrape, start services, install dependencies, deploy, restore, or modify a database without explicit approval.
- Never run `python -m src.scraper --url ...` or `--limit ...` without `--dry-run`. Current code globally marks unseen rows inactive after partial runs.
- Treat `--dry-run` as database-safe but **not network-free**: it still requests `sreality.cz`.
- Never run the full scraper test suite against a developer or production database. Repository/analysis fixtures issue `TRUNCATE ... CASCADE`. Use a disposable, dedicated test database.
- Never point portal integration tests at production even though current tests are read-only; use a disposable migrated test database.
- Do not expose `.env` values. Commit only `.env.example`; use placeholders in documentation and output.
- All schema changes require an Alembic migration plus synchronized scraper and portal ORM models.
- Back up and verify data before migrations or restore work. Do not alter the legacy SQL dump files casually.
- Keep scraping polite: retain delay, timeout, retry, and 429 handling; do not increase request concurrency without an explicit rate-limit design.
- `DBRealtorWeb` must use a database role that PostgreSQL itself restricts to read-only before it is considered safely read-only.
- Preserve unrelated working-tree changes. Do not commit or push unless explicitly requested.

## Common commands

From `DBRealtor/`:

```bash
python -m venv .venv
python -m pip install -e ".[dev]"
docker compose up -d db
alembic upgrade head

# Network-free unit subset
python -m pytest tests/scraper/test_parser.py tests/scraper/test_paginator.py -v

# Full suite: ONLY with DATABASE_URL pointing at a disposable test DB
python -m pytest tests/ -v

black --check src tests
isort --check-only src tests
mypy src
```

From `DBRealtorWeb/backend/` (with a migrated disposable/test PostgreSQL DSN):

```bash
python -m pip install -e ".[dev]"
python -m uvicorn src.main:app --reload --port 8000
python -m pytest tests/ -v
```

From `DBRealtorWeb/frontend/`:

```bash
npm ci
npm run dev
npm run lint
npm run build
```

## Change checklist

1. Read the nearest `CLAUDE.md`, relevant root onboarding doc, source, and tests.
2. Confirm whether the code is active or legacy before editing.
3. Keep scraper, schema, API response, frontend type, and documentation changes synchronized.
4. Add focused unit tests; isolate any database integration test with a disposable DSN.
5. Run the smallest safe checks first, then broader checks appropriate to the change.
6. Update root `docs/` and relevant `wiki/`/subproject docs when commands, architecture, APIs, schema, operations, or supported targets change. Remove stale claims rather than duplicating them.
