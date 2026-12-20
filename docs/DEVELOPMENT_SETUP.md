# DBRealtor development setup

## Prerequisites

Recommended development tools:

- Git.
- Python 3.12 or newer. The project currently imports and runs its offline tests on Python 3.13, but containers target 3.12.
- PostgreSQL 16, normally through Docker.
- Docker Engine/Desktop with the Compose v2 plugin.
- Node.js compatible with Vite 8 (use current Node 22 LTS or newer) and npm.
- Bash on Linux for production scripts. The scripts are not native PowerShell scripts.

Do not install Chrome, ChromeDriver, Selenium, MySQL, or Vagrant for the active application. Those belong to the legacy implementation. Playwright, parsel, and APScheduler remain declared Python dependencies but are not used by active runtime code.

## Environment files

Create local files from the examples and never commit them:

```bash
cp DBRealtor/.env.example DBRealtor/.env
cp DBRealtorWeb/.env.example DBRealtorWeb/.env
```

Use a generated local password. The two applications must reference the same database when they are run together. Do not paste real values into issues, logs, tests, or documentation.

### Scraper variables

| Variable | Required/used | Notes |
|---|---|---|
| `DATABASE_URL` | Required | Async SQLAlchemy DSN, `postgresql+asyncpg://...` |
| `DATABASE_URL_SYNC` | Required for Alembic | Sync psycopg2 DSN |
| `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB`, `POSTGRES_PORT` | Required by Compose | PostgreSQL container/bootstrap settings |
| `SCRAPE_DELAY_SECONDS` | Optional, used | Delay before requests; defaults to 1.5 seconds in code |
| `SCRAPE_MAX_RETRIES` | Optional, used | Retries after the initial request; defaults to 3 |
| `LOG_LEVEL`, `LOG_FORMAT` | Optional, used | `pretty` locally, `json` intended in production |
| `ALERT_EMAIL`, `SMTP_HOST`, `SMTP_PORT`, `SMTP_FROM` | Optional, used | Failure email; blank address disables it |
| `SCRAPE_USER_AGENT` | Documented but unused | Header is currently hard-coded |
| `SEARCH_CITIES` | Documented but unused | Targets are hard-coded in `pipeline.py` |
| `SCRAPE_CRON` | Documented but unused | Host cron controls the schedule |

The browser module reads its delay/retry settings at import time before `storage.session` loads `.env`. When running directly on the host, export variables in the shell or verify import order; Docker's `env_file` supplies them before process start.

### Portal variables

| Variable | Required/used | Notes |
|---|---|---|
| `DATABASE_URL` | Required | Async DSN used by FastAPI |
| `POSTGRES_*` | Used by portal development Compose | Creates its separate local PostgreSQL service |
| `SCRAPER_NETWORK` | Production Compose | External network name; supplied by the active deploy script |

For production, create a distinct PostgreSQL login with `CONNECT`, `USAGE`, and `SELECT` only for the portal. Reusing the scraper owner role does not enforce the promised read-only boundary.

## Recommended local topology

The most predictable local setup is one PostgreSQL instance from the scraper Compose file, with Python/Node processes on the host. This avoids the two development Compose files competing for host port 5432 and avoids the portal's fresh database lacking migrations.

### 1. Scraper Python environment

```bash
cd DBRealtor
python -m venv .venv

# Windows PowerShell
.\.venv\Scripts\Activate.ps1

# Linux/macOS
source .venv/bin/activate

python -m pip install --upgrade pip
python -m pip install -e ".[dev]"
```

### 2. Start a local database

```bash
cd DBRealtor
docker compose up -d db
docker compose ps
```

This is a state-changing operation. Confirm the `.env` target and port before running it. The portal development Compose also publishes 5432 and cannot run alongside this service without an override.

### 3. Apply the schema

Make sure `DATABASE_URL_SYNC` points to this local/disposable PostgreSQL instance:

```bash
cd DBRealtor
alembic current
alembic upgrade head
```

Do not generate or apply migrations from `DBRealtorWeb`; the scraper project owns the schema.

### 4. Run the FastAPI backend

Set `DATABASE_URL` to the local PostgreSQL host port (normally `localhost:5432`) and then:

```bash
cd DBRealtorWeb/backend
python -m venv .venv
python -m pip install -e ".[dev]"
python -m uvicorn src.main:app --reload --host 127.0.0.1 --port 8000
```

Useful local endpoints:

- API documentation: `http://localhost:8000/docs`
- Process health: `http://localhost:8000/health`

The health endpoint does not prove database connectivity. Confirm a database-backed API such as `/api/dashboard/summary` separately.

### 5. Run the frontend

```bash
cd DBRealtorWeb/frontend
npm ci
npm run dev
```

Open `http://localhost:5173`. Vite proxies `/api` to `http://localhost:8000`.

## Docker Compose caveats

- `DBRealtor/docker-compose.yml` calls its application service `app`; production Compose calls it `scraper`.
- The scraper local application service is behind the `prod` profile. Ordinary `docker compose up -d db` starts only PostgreSQL.
- `DBRealtorWeb/docker-compose.yml` creates a separate PostgreSQL volume but has no migration/init service. A fresh `docker compose up` therefore starts a healthy but schema-empty database and the API will fail on real queries until Alembic is run against that database.
- Both development stacks bind PostgreSQL to host port 5432.
- Dockerfiles install development dependencies into production images. The scraper Dockerfile also installs the project before copying `src/`; verify/fix the image build before relying on it.

## Running and debugging the scraper

The scraper has two modes, both of which contact the live source website:

```bash
# Database-safe, but performs external HTTP requests
python -m src.scraper --dry-run --url <approved-search-url> --limit 5

# Full database-writing run; production-scale and long-running
python -m src.scraper
```

Do not run either without approval. Never use `--url` or `--limit` on a database-writing run: the current final reconciliation globally deactivates every active listing not present in that partial ID set.

Debugging sequence without network access:

1. Use the JSON fixtures under `DBRealtor/tests/fixtures/`.
2. Run parser/paginator unit tests.
3. Mock `get_with_retry()` for new scraper behavior.
4. Use a disposable PostgreSQL database for repository behavior.
5. Only then request approval for a minimal live dry run.

## Tests and quality checks

### Network-free scraper unit subset

```bash
cd DBRealtor
python -m pytest tests/scraper/test_parser.py tests/scraper/test_paginator.py -v
```

### Destructive integration-test warning

`tests/storage/test_repository.py` and `tests/analysis/test_queries.py` run the following against `DATABASE_URL` before tests:

```sql
TRUNCATE listings, price_history, scrape_runs CASCADE;
```

Use a database created solely for tests, verify its name/host, apply Alembic, and only then run:

```bash
cd DBRealtor
python -m pytest tests/ -v
```

Never run the full suite against development data, migrated data, shared staging, or production.

### Portal backend tests

Portal router tests are read-only but require a migrated PostgreSQL database. Several current trend router tests use the obsolete `months`/`month` contract and must be updated before the suite can pass against the current API.

```bash
cd DBRealtorWeb/backend
python -m pytest tests/test_trends_helpers.py -v
python -m pytest tests/ -v   # only with an explicitly selected test DSN
```

### Static checks

```bash
cd DBRealtor
black --check src tests
isort --check-only src tests
mypy src

cd ../DBRealtorWeb/frontend
npm run lint
npm run build
```

At the assessment snapshot, Black would reformat 14 files, isort reports one file, and mypy reports two errors in `storage/repository.py`. Frontend ESLint passes. TypeScript compilation completed during the build attempt, but Vite could not load a local native Tailwind/Rolldown binding in the assessed Windows sandbox; reinstalling was intentionally not attempted.

## Current workstation readiness (2026-10-24)

Verified present:

- Git 2.46.1.
- Python 3.13.0 and a scraper `.venv` with core dependencies.
- Node 24.16.0 and npm 11.8.0.
- Frontend `node_modules` and ignored local `.env` files for both subprojects.
- 25 scraper parser/paginator tests passed.
- 5 backend helper tests passed.
- Frontend ESLint passed.

Not ready/verified:

- Docker and Docker Compose are unavailable on `PATH`.
- No disposable PostgreSQL test service was verified.
- Bash execution was unavailable in the sandbox.
- Full scraper and portal integration suites were intentionally not run.
- The frontend Vite bundle did not complete in this environment because a native module could not load.

The environment is suitable for offline Python/frontend editing and unit checks, but not yet for complete database, Compose, or deployment work.

## Production operations

Production runbooks live under `wiki/runbooks/`. Treat deployment, live scrape, migration, backup rotation, and restore as separately approved operations. The active entry points are:

- `DBRealtor/scripts/deploy.sh`
- `DBRealtor/scripts/run_nightly.sh`
- `DBRealtor/scripts/healthcheck.py`
- `DBRealtor/scripts/backup_db.sh`
- `DBRealtor/scripts/backup_verify.sh`
- `DBRealtor/scripts/backup_upload.sh`
- `DBRealtorWeb/deploy.sh`

Do not use `DBRealtorWeb/scripts/deploy.sh` until its branch and external-network handling are reconciled with the production Compose file.
