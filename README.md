# Local RisingWave + Redpanda + JR (IoT machinery) demo

A self-contained local playground for stream analytics on RisingWave,
fed by a Redpanda (Kafka-compatible) broker, with synthetic IoT
machinery telemetry produced by [JR](https://jrnd.io).

## Stack

| Service          | Host ports   | Role                                          |
| ---------------- | ------------ | --------------------------------------------- |
| redpanda         | 9092, 9644   | Single-node Kafka-API broker                  |
| redpanda-console | 8082         | Web UI for topics / messages                  |
| risingwave       | 4566, 5691   | RisingWave (Postgres wire + dashboard)        |
| jr               | —            | Producer streaming `fleet_mgmt_sensors`       |
| rustfs           | 9000, 9001   | Local S3-compatible object store + console    |
| iceberg-rest     | 8181         | Local Iceberg REST catalog                    |

## Components

### redpanda

A Kafka-API-compatible event broker. Runs as a single node in
`dev-container` mode (KRaft, no Zookeeper, RF=1 by default). Serves
two listeners:

- `redpanda:29092` — for in-network producers/consumers (JR, RisingWave).
- `localhost:9092` — for clients running on the host (e.g. `kcat`).

Holds the `machinery` topic that everything else reads/writes.

### redpanda-console

Web UI ([http://localhost:8082](http://localhost:8082)) for inspecting
brokers, topics, partitions, consumer groups, and live messages.
Read-only sanity check that data is actually flowing.

### risingwave

A streaming SQL database. Runs in `single_node` mode, exposing:

- `:4566` — Postgres wire protocol; any Postgres client (psql, DBeaver,
  drivers) can connect with `dev` / `root` (no password).
- `:5691` — built-in web dashboard.

It pulls from the Kafka topic via `CREATE SOURCE`, computes
incremental results in materialized views, and serves them on the
Postgres wire — queries against an MV return the latest streaming
state without re-scanning Kafka.

The demo's MVs retain only the last 10 minutes of closed 1-minute
windows; older rows are evicted from MV state, not just hidden.

### jr

A synthetic-data producer ([jrnd.io](https://jrnd.io)). Runs the
`fleet_mgmt_sensors` template, which emits JSON like:

```json
{"vehicle_id": 4728, "engine_temperature": 193, "average_rpm": 3124}
```

at ~2 msg/sec into the `machinery` topic. Configured via
[jr/jrconfig.json](jr/jrconfig.json) (schema-registry disabled — we
want raw JSON) and [jr/kafka/config.properties](jr/kafka/config.properties)
(broker address).

### rustfs

A self-hosted, S3-compatible object store ([rustfs/rustfs](https://github.com/rustfs/rustfs),
Apache 2.0, written in Rust). Plays the role MinIO plays in most Iceberg
demos: it holds the Parquet data files and Iceberg metadata files that
RisingWave's Iceberg sinks will write. Two listeners:

- `:9000` — S3 API. RisingWave and the catalog talk to this.
- `:9001` — web console. Default credentials `rustfsadmin` / `rustfsadmin`.

In-network hostname is `rustfs`; data lives in the named volume
`rustfs-data` and is wiped by `docker compose down -v`.

### iceberg-rest

An Iceberg REST catalog ([tabulario/iceberg-rest](https://hub.docker.com/r/tabulario/iceberg-rest))
backed by the `rustfs` warehouse. Tracks which metadata file is the
current snapshot of each Iceberg table so concurrent writers don't
clobber each other. Reachable on host port `8181` and from inside the
compose network at `http://iceberg-rest:8181`. Configured for path-style
S3 access against `http://rustfs:9000` with placeholder region
`us-east-1` (required by the AWS SDK even though `rustfs` ignores it).

> **Note:** `rustfs` and `iceberg-rest` are scaffolding for the Iceberg
> sinks defined in `sql/03_sinks.sql` (not yet committed — see
> [openspec/changes/2026-04-30-add-local-iceberg-sinks/](openspec/changes/2026-04-30-add-local-iceberg-sinks/)).
> Until that file lands, the two services come up but sit idle.

### sql/

- [sql/01_source.sql](sql/01_source.sql) — `CREATE SOURCE machinery`
  binding the Kafka topic to a typed RisingWave source
  (`vehicle_id`, `engine_temperature`, `average_rpm`),
  `FORMAT PLAIN ENCODE JSON`, starting from earliest offset. Declares
  a 5-second watermark on `_rw_kafka_timestamp` so downstream windows
  can close and release state.
- [sql/02_analytics.sql](sql/02_analytics.sql) — two materialized views,
  both rolling 10-minute bounded views (not unbounded logs):
  - `mv_vehicle_metrics_1m` — 1-minute tumbling-window averages of
    engine temperature and RPM, per vehicle. Emits each window once
    on close, then evicts windows older than 10 minutes from state.
  - `mv_hot_engines` — vehicles whose 1-min average temperature has
    crossed the 230 threshold (rolling alert). Reads from
    `mv_vehicle_metrics_1m` and inherits the 10-minute bound.

## Bring it up

```sh
# Start the broker, console, RisingWave, and the Iceberg backing services.
docker compose up -d redpanda redpanda-console risingwave rustfs iceberg-rest

# Pre-create the topic with RF=1 (single-broker dev cluster).
docker compose exec redpanda rpk topic create machinery --partitions 1 --replicas 1

# Now start the producer.
docker compose up -d jr
```

`rustfs` and `iceberg-rest` are optional today — nothing in `sql/` yet
uses them — but starting them now means the stack is ready when the
Iceberg sinks land. Skip them with `docker compose up -d redpanda
redpanda-console risingwave jr` if you want a leaner local stack.

## Verify the stream

- Open the Redpanda Console at <http://localhost:8082> and confirm the
  `machinery` topic has messages flowing (~2/sec).
- Or from the CLI: `docker compose exec redpanda rpk topic consume machinery -n 3`

## Wire up RisingWave

If you have `psql` on the host:

```sh
psql -h localhost -p 4566 -d dev -U root -f sql/01_source.sql
psql -h localhost -p 4566 -d dev -U root -f sql/02_analytics.sql
```

Otherwise use an ephemeral psql container on the compose network:

```sh
cat sql/01_source.sql | docker run --rm -i --network risingwave_default \
  postgres:16-alpine psql -h risingwave -p 4566 -d dev -U root
cat sql/02_analytics.sql | docker run --rm -i --network risingwave_default \
  postgres:16-alpine psql -h risingwave -p 4566 -d dev -U root
```

Re-applying these files against an instance that already has the old
MVs/source requires a destructive drop first, since the source DDL is
changing (a `WATERMARK` clause was added):

```sql
DROP MATERIALIZED VIEW IF EXISTS mv_hot_engines;
DROP MATERIALIZED VIEW IF EXISTS mv_vehicle_metrics_1m;
DROP MATERIALIZED VIEW IF EXISTS mv_vehicle_metrics_1m_closed;
DROP SOURCE IF EXISTS machinery;
```

Then re-run `01_source.sql` and `02_analytics.sql`.

## Inspect results

```sql
SELECT * FROM mv_vehicle_metrics_1m ORDER BY window_start DESC LIMIT 10;
SELECT * FROM mv_hot_engines;
```

Rows older than ~10 minutes are no longer present in either MV — the
state-cleaning operator evicts them once the watermark advances past
their `window_end + 10 minutes`.

The RisingWave dashboard is at <http://localhost:5691>.

## Tear down

```sh
docker compose down -v
```

`-v` also wipes the `rustfs-data` named volume, so any Iceberg files
written during the session are removed. This is intentional for a
playground.
