---
name: dbrealtor-operations
description: Operate DBRealtor's production scraper and PostgreSQL on its VPS. Start and monitor a scrape, diagnose failures, and inspect or create verified backups.
---

# DBRealtor operations

Use this skill for operational work on the active scraper deployment. The production host is `78.47.177.121`, SSH account `dbrealtor`, project directory `/opt/DBRealtor/DBRealtor`, and server timezone `Etc/UTC`. Prefer an existing authenticated SSH session. From Windows PowerShell, connect with the user's configured key; never print or copy private key contents or passwords.

Read the repository `AGENTS.md` and relevant runbook before production actions. Treat the active deployment as:

```text
host cron -> scripts/run_nightly.sh -> one-shot Docker scraper -> PostgreSQL container
```

## Authorization and safety

- Status checks and log inspection are read-only and can be done directly.
- Starting a live scrape contacts `sreality.cz` and writes listing and scrape-run data to production PostgreSQL. Do it only when the user explicitly asks for or approves that run.
- Creating a backup writes files and `backup_db.sh` also removes local backups older than seven days. Run it only with explicit user approval.
- `backup_upload.sh` uploads data to Backblaze B2 and hard-deletes older remote backups during rotation. Require explicit approval for that upload and deletion.
- Treat restore, migration, deployment, database mutation, and service restart as separate production actions requiring explicit approval. Never use `docker compose down -v`, volume removal, or `TRUNCATE` as troubleshooting.
- Do not run the full test suite against this production database. Some repository fixtures truncate tables.
- Do not expose `.env`, database credentials, B2 credentials, or SSH secrets in output.

## Connect and locate the deployment

Use the existing SSH session when available. Otherwise, from Windows PowerShell:

```powershell
ssh -i "$env:USERPROFILE\.ssh\hetzner\id_ed_hetzner" -o IdentitiesOnly=yes dbrealtor@78.47.177.121
```

On the server:

```bash
cd /opt/DBRealtor/DBRealtor
```

The production Compose file is `docker-compose.prod.yml`. Cron runs the scraper daily at 02:00 UTC, the local database dump at 03:00 UTC, and the B2 upload/verification at 03:15 UTC. The actual schedule is host cron; `SCRAPE_CRON` is unused.

## Check scraper and database status

Run read-only checks:

```bash
date -Is
crontab -l
docker compose -f docker-compose.prod.yml ps -a
docker ps --filter name=dbrealtor-scraper-run --format '{{.Names}} {{.Status}} {{.RunningFor}}'
ps -eo pid,etime,args | grep -E '[r]un_nightly|[d]ocker compose.*scraper|[s]rc.scraper|[p]ython.*scraper'
docker compose -f docker-compose.prod.yml exec -T db pg_isready
tail -n 60 logs/cron.log
tail -n 20 logs/failed_runs.log
```

`docker compose ps` may show only the database because the scraper is started with `docker compose run --rm`; also inspect `docker ps` for the generated `dbrealtor-scraper-run-*` container and check processes/logs. Never dump the full `cron.log`: it can be very large.

For recent database scrape-run summaries, use a read-only query:

```bash
docker compose -f docker-compose.prod.yml exec -T db sh -lc 'psql -U "$POSTGRES_USER" "$POSTGRES_DB" -c "SELECT started_at, finished_at, status, listings_found, listings_new, listings_updated, jsonb_array_length(COALESCE(errors, jsonb_build_array())) AS error_count FROM scrape_runs ORDER BY started_at DESC LIMIT 5;"'
```

The pipeline gathers listing IDs for all ten configured city/property targets before it opens a `scrape_runs` row or begins detail upserts. During that discovery phase, HTTP 200 responses and increasing page counts show that network collection is progressing, but do not yet prove database writes have started. Afterward, look for `scrape_run_started` and periodic `scrape_progress` events. A successful finish emits `scrape_complete` and `[run_nightly] ... scrape complete.`

## Start a live scrape

Only after explicit user approval, confirm PostgreSQL is healthy and that no scraper process or run container is active. Then start the exact cron wrapper in the background so SSH disconnection does not stop it:

```bash
cd /opt/DBRealtor/DBRealtor
nohup bash scripts/run_nightly.sh >> logs/cron.log 2>&1 < /dev/null &
```

Check immediately that one run container/process appears and that new log timestamps advance. Do not launch another copy if the launch command takes time to return; inspect process/container state first. The wrapper runs `docker compose -f ... run --rm scraper`, logs a completion/failure marker, and returns nonzero on failure.

## Diagnose failures

1. Record server time, active processes, container state, database readiness, and the final bounded portion of `cron.log`.
2. Inspect `logs/failed_runs.log` and the latest database scrape-run row for run ID, status, counts, and errors. Parse/404 warnings can occur for stale source listings; distinguish those from a fatal pipeline exception and the final run status.
3. For database connection failures, correlate the failure timestamp with PostgreSQL logs and container start/restart state:

   ```bash
   docker logs --since 2h dbrealtor-db-1 2>&1 | tail -n 150
   docker inspect --format 'started={{.State.StartedAt}} restart_count={{.RestartCount}} status={{.State.Status}}' dbrealtor-db-1
   ```

   A PostgreSQL `received fast shutdown request` followed by `FATAL: terminating connection due to administrator command` at the same time as SQLAlchemy `asyncpg ... connection is closed` confirms the database was stopped/restarted while the scraper held a connection. State that the initiator is unknown unless host service/audit logs identify it. The unprivileged `dbrealtor` account may not be allowed to read the system Docker journal; report that limitation instead of guessing or using `sudo` without approval.

4. Confirm PostgreSQL is healthy before any retry. A connection lost during an in-flight upsert fails that scrape operation; `pool_pre_ping` can detect an idle stale connection on a later checkout but cannot prevent a database shutdown or recover the interrupted transaction. Do not automatically retry a full production scrape after a failure; ask for approval if a new run was not already authorized.

## Database backups

- `scripts/backup_db.sh` runs `pg_dump` through the database container and writes `backups/sreality_YYYY-MM-DD.sql.gz`. It keeps seven days of local dumps and deletes older matching dumps. A same-day rerun targets the same filename.
- `scripts/backup_verify.sh <file>` checks file size, gzip integrity, PostgreSQL dump completion trailer, required table COPY blocks (`listings`, `price_history`, `scrape_runs`), a minimum listing-row count, and continuity against the previous `.ok` proof. On success it writes `<file>.ok`; account for that filesystem mutation.
- `scripts/backup_upload.sh` verifies the day's dump, uploads the dump and proof to `b2:dbrealtor-backups`, and rotates remote storage to the newest 14 dumps using hard delete. A failed verification aborts upload and rotation.
- There is no general-purpose production restore script. Do not improvise a restore from a backup or use deployment scripts as a restore command. Read the relevant migration/restore runbook, verify a backup, and obtain explicit authorization before restoring.

Read-only backup inventory/integrity checks:

```bash
ls -lh backups/sreality_*.sql.gz
gzip -t backups/sreality_YYYY-MM-DD.sql.gz
```

To create, verify (which writes a sidecar), upload, rotate, or restore backups, follow the authorization rules above and report the exact file, verification result, and destination. Never print secret environment values.
