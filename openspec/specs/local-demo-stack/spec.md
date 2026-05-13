# local-demo-stack Specification

## Purpose

Describes the self-contained local playground (Redpanda + RisingWave + JR + Redpanda Console) wired through a single `docker-compose.yml`, plus the SQL files and verification flow that exercise it. Establishes the baseline contract for the four-service topology, the dual-listener Redpanda setup, the JR producer's topic and pacing, the `machinery` Kafka source, and the two materialized views at the level of column shape and aggregation semantics.

## Requirements

### Requirement: Single-command bring-up

The playground SHALL come up in full from a single `docker compose up -d` invocation in the repository root, with no manual pre-step on the host (no broker install, no JR install, no topic pre-creation).

#### Scenario: Cold bring-up on an empty host

- **WHEN** a user with only Docker installed clones the repo and runs `docker compose up -d`
- **THEN** all four services (`redpanda`, `redpanda-console`, `risingwave`, `jr`) reach a running state
- **AND** no further host-side installation is required to reach the verification flow

#### Scenario: Idempotent re-up

- **WHEN** the user runs `docker compose up -d` a second time against an already-running stack
- **THEN** no service is recreated unnecessarily and no error is raised

#### Scenario: Clean teardown

- **WHEN** the user runs `docker compose down -v`
- **THEN** all four containers are removed
- **AND** any named volumes created by the stack are removed so the next bring-up starts from empty state

### Requirement: Four-service topology

The compose stack SHALL define exactly the services `redpanda`, `redpanda-console`, `risingwave`, and `jr`, each with the role described below, and SHALL declare service dependencies so dependents wait for `redpanda` to be healthy before starting.

#### Scenario: Service inventory

- **WHEN** a user inspects `docker compose config --services`
- **THEN** the listed services are exactly `redpanda`, `redpanda-console`, `risingwave`, and `jr`

#### Scenario: Dependents wait for the broker

- **WHEN** the stack is brought up cold
- **THEN** `redpanda-console`, `risingwave`, and `jr` only start after `redpanda` reports a healthy state via its healthcheck

### Requirement: Pinned container image versions

Every service in the compose stack SHALL reference its container image by a specific pinned tag (or digest), not the floating `latest` tag, so that the playground is reproducible across hosts and across time. The pinned tags SHALL be:

- `redpanda` → `redpandadata/redpanda:v26.1.6`
- `redpanda-console` → `redpandadata/console:v3.7.2`
- `risingwave` → `risingwavelabs/risingwave:v2.8.2`
- `jr` → `ghcr.io/jrnd-io/jr:v0.4.0`

#### Scenario: No floating tags

- **WHEN** a reviewer reads the `image:` field of every service in `docker-compose.yml`
- **THEN** none of the four image references end in `:latest` or omit a tag
- **AND** each tag is a concrete version identifier (semver, dated, or digest)

#### Scenario: Pinned tags pull and run

- **WHEN** a user runs `docker compose pull` on a host that has never pulled these images
- **THEN** all four pinned images resolve and download successfully
- **AND** `docker compose up -d` brings the stack to a running state with the pinned versions

### Requirement: Redpanda dual-listener contract

The `redpanda` service SHALL expose two Kafka listeners: an in-network listener advertised as `redpanda:29092` for other compose services, and a host-facing listener advertised as `localhost:9092` for clients running on the developer's machine.

#### Scenario: In-network clients use the internal advertised address

- **WHEN** `risingwave` or `jr` connect to Kafka
- **THEN** they use `redpanda:29092` as their bootstrap server
- **AND** the connection succeeds without any host-port mapping being involved

#### Scenario: Host clients use the OUTSIDE listener

- **WHEN** a host-side client (kcat, rpk on the host, etc.) targets `localhost:9092`
- **THEN** the connection succeeds and produced/consumed records flow through the same broker as in-network clients

### Requirement: Redpanda Console host endpoint

The `redpanda-console` service SHALL expose its web UI on host port `8082` mapped to the container's port `8080` (i.e., compose mapping `8082:8080`), and SHALL be configured to read brokers from the in-network Redpanda listener `redpanda:29092`.

#### Scenario: Console reachable on host port 8082

- **WHEN** a user opens `http://localhost:8082` in a browser while the stack is up
- **THEN** the Redpanda Console UI loads
- **AND** the broker overview shows the `redpanda` broker as reachable

#### Scenario: Console reads from the in-network listener

- **WHEN** a reviewer inspects the `redpanda-console` service environment in `docker-compose.yml`
- **THEN** the broker address used by the console is `redpanda:29092`
- **AND** it is not the host-facing `localhost:9092` listener

### Requirement: RisingWave single-node Postgres endpoint

The `risingwave` service SHALL run in `single_node` mode and SHALL expose its Postgres-compatible SQL endpoint on host port `4566` and its dashboard on host port `5691`.

#### Scenario: psql connects to the demo database

- **WHEN** a user runs `psql -h localhost -p 4566 -d dev -U root` from the host while the stack is up
- **THEN** the connection succeeds and the user reaches an interactive SQL prompt
- **AND** standard SQL statements (e.g., `SELECT 1;`) succeed

### Requirement: JR producer streams the fleet_mgmt_sensors template

The `jr` service SHALL run JR's `fleet_mgmt_sensors` template against the in-network Redpanda listener, write to a topic named `machinery`, and pace emission at roughly two records per second by default, continuing until the container is stopped.

#### Scenario: Topic is populated continuously

- **WHEN** the stack has been up for at least one minute
- **THEN** the `machinery` topic exists on Redpanda
- **AND** new records continue to arrive at approximately the configured pacing for as long as the `jr` container runs

#### Scenario: Each record carries the expected fields

- **WHEN** any single record from the `machinery` topic is decoded as JSON
- **THEN** it contains numeric fields corresponding to vehicle identity, engine temperature, and average RPM, suitable for ingestion by the `machinery` source

### Requirement: machinery Kafka source

`sql/01_source.sql` SHALL define a RisingWave source named `machinery` that consumes the Redpanda `machinery` topic with `FORMAT PLAIN ENCODE JSON`, exposes columns `vehicle_id INT`, `engine_temperature INT`, and `average_rpm INT`, uses `redpanda:29092` as the bootstrap server, and starts ingesting from the earliest available offset.

#### Scenario: Source DDL applies cleanly on a fresh instance

- **WHEN** a user runs `psql -h localhost -p 4566 -d dev -U root -f sql/01_source.sql` against a freshly-started RisingWave
- **THEN** the source `machinery` is created without error
- **AND** `SHOW SOURCES` lists `machinery`

#### Scenario: Source schema matches JR's payload

- **WHEN** a downstream query reads from `machinery`
- **THEN** each row exposes integer-valued `vehicle_id`, `engine_temperature`, and `average_rpm` columns
- **AND** records produced by JR earlier than the source-creation time are still ingested because the source uses earliest-offset start

### Requirement: 1-minute per-vehicle metrics MV

`sql/02_analytics.sql` SHALL create a materialized view `mv_vehicle_metrics_1m` that aggregates `machinery` into 1-minute tumbling windows keyed by `vehicle_id`, exposing `vehicle_id`, `window_start`, `window_end`, `avg_engine_temperature`, `avg_rpm`, and `sample_count`.

#### Scenario: MV is created and produces rows

- **WHEN** the SQL file is applied while JR is running
- **THEN** `mv_vehicle_metrics_1m` is created without error
- **AND** within ~2 minutes a `SELECT * FROM mv_vehicle_metrics_1m LIMIT 1` query returns at least one row

#### Scenario: Window granularity is one minute

- **WHEN** any row of `mv_vehicle_metrics_1m` is inspected
- **THEN** `window_end - window_start` equals one minute

#### Scenario: Aggregations are over the configured columns

- **WHEN** a row is read
- **THEN** `avg_engine_temperature` is the mean of `engine_temperature` over the window for that `vehicle_id`
- **AND** `avg_rpm` is the mean of `average_rpm` over the same window
- **AND** `sample_count` is the number of source records contributing to the row

### Requirement: Hot-engine alert MV

`sql/02_analytics.sql` SHALL create a materialized view `mv_hot_engines` that selects rows from `mv_vehicle_metrics_1m` whose `avg_engine_temperature` is strictly greater than `230`, preserving the `vehicle_id`, `window_start`, `window_end`, `avg_engine_temperature`, and `avg_rpm` columns.

#### Scenario: Strictly-greater-than threshold

- **WHEN** an `mv_vehicle_metrics_1m` row has `avg_engine_temperature = 230`
- **THEN** that row does NOT appear in `mv_hot_engines`

- **WHEN** an `mv_vehicle_metrics_1m` row has `avg_engine_temperature = 230.5`
- **THEN** that row appears in `mv_hot_engines`

#### Scenario: Schema is a projection of the upstream MV

- **WHEN** a row is read from `mv_hot_engines`
- **THEN** it exposes exactly `vehicle_id`, `window_start`, `window_end`, `avg_engine_temperature`, `avg_rpm`

### Requirement: Verification flow documented in README

The README SHALL document the bring-up sequence as: (1) `docker compose up -d`, (2) connect with psql to `localhost:4566` as `root`/`dev`, (3) apply `sql/01_source.sql` then `sql/02_analytics.sql`, (4) inspect MVs, (5) tear down with `docker compose down -v`.

#### Scenario: Following the README end to end works

- **WHEN** a user follows the README steps in order on a fresh checkout
- **THEN** each step succeeds without requiring undocumented commands
- **AND** the inspection step returns at least one row from `mv_vehicle_metrics_1m`
