# Development and Operations Guide

## Configuration

Copy `.env.example` to `.env`. The defaults are safe only for a local workstation.

Important settings:

| Variable | Meaning |
|---|---|
| `*_PORT` | Localhost-only published ports; change them when another tool owns a default |
| `POSTGRES_*` | Local database name and credentials |
| `PGBOUNCER_*` | PgBouncer client limit, server pool size and PostgreSQL connection cap |
| `APP_DB_MAX_POOL_SIZE` | Npgsql client-side pool size per API/worker instance |
| `KAFKA_CLUSTER_ID` | Stable KRaft cluster ID for the local volume |
| `GRAFANA_ADMIN_*` | Local Grafana login |
| `PAYMENT_FAILURE_RATE` | Simulated rejection probability from `0` to `1` |
| `LOG_LEVEL` | Application structured-log level |

## Start and verify

```bash
cp .env.example .env
make config
make up
make status
make smoke
```

The first start can take several minutes while images are downloaded and built. Kafka topic initialization and PostgreSQL schema initialization are one-shot containers and should exit successfully.

The API and worker target .NET 10. Install a .NET 10 SDK to build them outside Docker; `global.json` accepts the latest installed .NET 10 feature band. The frontend uses Next.js 16 and requires Node.js 20.9 or newer. Docker supplies both runtimes.

Build or run the frontend locally:

```bash
cd apps/frontend
npm ci
API_INTERNAL_URL=http://127.0.0.1:3008 npm run dev
```

The production frontend image uses Next.js standalone output and proxies browser `/api/*` calls to `API_INTERNAL_URL` at runtime.

## Build the .NET backend

```bash
dotnet restore OrderFlow.sln
dotnet build OrderFlow.sln -c Release --no-restore
```

Run services directly while PostgreSQL, Kafka, and the collector are available. Set the OTLP endpoint to the collector's published HTTP port (`4328` by default):

```bash
export OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4328
export OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf
dotnet run --project apps/api
dotnet run --project apps/worker
```

The environment-variable contract is the same in Docker and local execution. The application defaults connect to PgBouncer on `6438` and Kafka on `29098`; Compose injects the internal container addresses.

## Debugging commands

```bash
docker compose logs -f api worker
docker compose logs kafka kafka-init
docker compose exec postgres psql -U orderflow -d orderflow
# PgBouncer admin console: SHOW POOLS; SHOW STATS; SHOW CLIENTS;
make pgbouncer         # interactive console
make pgbouncer-stats   # one-shot pools, stats and PostgreSQL backend count
docker compose exec kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server kafka:9092 --list
docker compose exec kafka /opt/kafka/bin/kafka-consumer-groups.sh \
  --bootstrap-server kafka:9092 --group orderflow-worker --describe
dotnet-counters monitor --name OrderFlow.Api
dotnet-trace collect --name OrderFlow.Worker
```

## Resetting local data

This removes the project containers and Docker volumes, including local orders, Kafka records, and Grafana state:

```bash
make clean
```

Then run `make up` to rebuild a fresh environment.

## Connection pooling (PgBouncer)

The API and worker connect to PostgreSQL through PgBouncer in **transaction** pooling mode. A server connection is assigned to a client only for the length of one transaction, so many application connections share a small number of PostgreSQL backends.

There are two pools in the path:

1. Npgsql keeps up to `APP_DB_MAX_POOL_SIZE` client connections to PgBouncer per process.
2. PgBouncer keeps up to `PGBOUNCER_DEFAULT_POOL_SIZE` server connections to PostgreSQL (plus a small reserve), capped by `PGBOUNCER_MAX_DB_CONNECTIONS`.

`PGBOUNCER_MAX_CLIENT_CONN` must be greater than the sum of all application pools. `PGBOUNCER_MAX_DB_CONNECTIONS` must stay below PostgreSQL `max_connections` (100 by default).

Rules for database code under transaction pooling:

- Keep all statements that depend on session state inside one explicit transaction. Use `SET LOCAL`, not `SET`.
- Do not use `LISTEN`/`NOTIFY`, session-level advisory locks (`pg_advisory_lock`), `WITH HOLD` cursors or temporary tables that outlive a transaction.
- Keep transactions short. A transaction holds a PostgreSQL connection for its whole duration, including any non-database work done inside it.
- Npgsql must use `No Reset On Close=true`; PgBouncer does not run a reset query in transaction mode.
- Protocol-level prepared statements are supported (`max_prepared_statements = 200`), so Npgsql `Max Auto Prepare` can be enabled later if needed.

Schema migrations and admin tools that need session features should connect to PostgreSQL directly on `POSTGRES_PORT` (`5438`). PgBouncer metrics are scraped by Prometheus from `pgbouncer-exporter` and shown in the "PgBouncer connection pooling" row of the OrderFlow Overview dashboard, with `PgBouncerDown` and `PgBouncerClientsWaiting` alerts.

## Changing database schema

Files under `database/init` run only when PostgreSQL creates an empty data volume. During early development, add a numbered SQL file and recreate the local volume. When the application matures, introduce a dedicated migration tool instead of relying on initialization scripts.

## Adding Kafka events

1. Document the event and ownership in `docs/architecture.md`.
2. Add the topic to `docker/kafka/create-topics.sh`.
3. Use a versioned envelope and retain backward compatibility.
4. Add producer and consumer metrics.
5. Add duplicate-delivery and invalid-payload tests.
6. Define retry and DLQ behavior before deployment.

## Production gaps

Before deploying outside a local learning environment:

- Use managed or clustered PostgreSQL and Kafka.
- Run PgBouncer with TLS on both sides and an `auth_query` user instead of a plain-text userlist, and run more than one instance.
- Move secrets to a secrets manager and rotate them.
- Enable authentication, authorization, encryption, and network controls.
- Build immutable versioned images in CI and scan/sign them.
- Use a real migration workflow and tested backups.
- Add Kafka/PostgreSQL/container exporters and capacity alerts (a PgBouncer exporter is already included).
- Define ownership, escalation paths, runbooks, and an incident process.
- Load-test SLOs and size retention/resource limits.
