## ADDED Requirements

### Requirement: Local object store and catalog services

The compose stack SHALL include a single-node S3-compatible object store and a local Iceberg REST catalog, both running on the developer's machine, so that RisingWave Iceberg sinks have a target without any cloud dependency. Both services SHALL use pinned image tags (no `:latest`), expose host ports for inspection, and persist their state in named compose volumes that are wiped by `docker compose down -v`.

#### Scenario: Object store reachable on the host

- **WHEN** the stack is brought up via `docker compose up -d` and reaches a healthy state
- **THEN** an S3-compatible API is reachable at `http://localhost:9000`
- **AND** a web console for the same object store is reachable at `http://localhost:9001`
- **AND** the object store is reachable from inside the compose network at the in-network hostname `rustfs` on port `9000`

#### Scenario: Iceberg REST catalog reachable on the host

- **WHEN** the stack is healthy
- **THEN** the Iceberg REST catalog is reachable at `http://localhost:8181` from the host
- **AND** is reachable from inside the compose network at `http://iceberg-rest:8181`
- **AND** is configured to use the in-network object store as its warehouse, not a cloud bucket

#### Scenario: No floating tags on new services

- **WHEN** a reviewer reads the `image:` field for the object store, the catalog, and any one-shot bootstrap container in `docker-compose.yml`
- **THEN** none of those references end in `:latest` or omit a tag
- **AND** each tag is a concrete version identifier (semver, dated, or digest)

#### Scenario: Volumes wiped on teardown

- **WHEN** a user runs `docker compose down -v` after the stack has been writing Iceberg data
- **THEN** the named volume backing the object store is removed
- **AND** the next `docker compose up -d` starts from an empty warehouse with no leftover Iceberg files

### Requirement: Warehouse bucket exists before sinks run

The warehouse bucket (or equivalent prefix) that the Iceberg REST catalog points at SHALL exist by the time `sql/03_sinks.sql` is applied, on a clean bring-up, without requiring undocumented manual setup. The mechanism MAY be a one-shot bootstrap container in compose or a single host-side command in the README, as long as the documented bring-up flow is sufficient end-to-end.

#### Scenario: Clean bring-up creates the warehouse

- **WHEN** a user clones the repo on a fresh host, runs `docker compose up -d`, then follows the documented bring-up commands in order
- **THEN** by the time the user is asked to apply `sql/03_sinks.sql`, the warehouse bucket exists in the object store
- **AND** applying `sql/03_sinks.sql` succeeds without "bucket not found" or equivalent errors

#### Scenario: Bootstrap is idempotent

- **WHEN** the documented bring-up flow is run a second time against an already-initialised stack
- **THEN** the bootstrap step does not fail because the bucket already exists
- **AND** existing warehouse contents are not deleted by the bootstrap step

### Requirement: Raw machinery Iceberg sink

`sql/03_sinks.sql` SHALL define an append-only RisingWave Iceberg sink named `machinery_raw` whose source is the `machinery` Kafka source defined in `sql/01_source.sql`. The sink SHALL target a table in the local Iceberg REST catalog (e.g. `default.machinery_raw`) backed by the local object store. Its column schema SHALL mirror the columns of the `machinery` source (`vehicle_id INT`, `engine_temperature INT`, `average_rpm INT`), optionally augmented with the source's event-time column.

#### Scenario: Sink DDL applies cleanly on a fresh instance

- **WHEN** a user applies `sql/01_source.sql`, `sql/02_analytics.sql`, then `sql/03_sinks.sql` in order against a freshly-started RisingWave with the catalog and object store running
- **THEN** the sink `machinery_raw` is created without error
- **AND** `SHOW SINKS` lists `machinery_raw`

#### Scenario: Sink reads from the unbounded source

- **WHEN** a reviewer inspects the `CREATE SINK machinery_raw` statement
- **THEN** the `FROM` clause references the `machinery` source, not any downstream materialized view
- **AND** the sink type is append-only

#### Scenario: Raw rows land in the Iceberg table

- **WHEN** JR has been producing into the `machinery` topic for at least a few seconds after `machinery_raw` is created
- **THEN** at least one Parquet data file appears under the `machinery_raw` table prefix in the object store
- **AND** Iceberg metadata files (manifest list, manifest, table metadata JSON) appear under the same prefix
- **AND** the rows captured in those Parquet files have integer-valued `vehicle_id`, `engine_temperature`, and `average_rpm` consistent with what `rpk topic consume machinery` returns

### Requirement: Per-minute vehicle metrics Iceberg sink reads from the unbounded closed-window MV

`sql/03_sinks.sql` SHALL define an append-only Iceberg sink named `vehicle_metrics_1m_iceberg` whose source is `mv_vehicle_metrics_1m_closed` (the internal EMIT-ON-WINDOW-CLOSE materialized view in `sql/02_analytics.sql`), NOT the public 10-minute-bounded `mv_vehicle_metrics_1m`. The sink targets a table in the local Iceberg catalog (e.g. `default.vehicle_metrics_1m`). Its column schema SHALL mirror `mv_vehicle_metrics_1m_closed` — `vehicle_id`, `window_start`, `window_end`, `avg_engine_temperature` (FLOAT), `avg_rpm` (FLOAT), `sample_count`.

#### Scenario: Sink reads from the unbounded MV, not the bounded public view

- **WHEN** a reviewer reads the `CREATE SINK vehicle_metrics_1m_iceberg` statement
- **THEN** its `FROM` clause references `mv_vehicle_metrics_1m_closed`
- **AND** does NOT reference `mv_vehicle_metrics_1m`

#### Scenario: One row per closed window arrives in Iceberg

- **WHEN** a 1-minute window has closed (the source watermark advanced past `window_end`) and at least one Parquet file commit has happened on the sink
- **THEN** the Iceberg `vehicle_metrics_1m` table contains exactly one row for that `(vehicle_id, window_start)` pair
- **AND** that row's `window_end - window_start` equals one minute
- **AND** that row's `avg_engine_temperature`, `avg_rpm`, and `sample_count` match the values that `mv_vehicle_metrics_1m_closed` emitted on close

#### Scenario: Iceberg history outlives the 10-minute MV bound

- **WHEN** more than 10 minutes have elapsed since a window's `window_end` and that window's row has been evicted from `mv_vehicle_metrics_1m`
- **THEN** the corresponding row is still present in the Iceberg `vehicle_metrics_1m` table
- **AND** querying the Iceberg table (with any Iceberg-aware reader) returns rows whose `window_end` is older than the 10-minute MV bound

### Requirement: Hot-engine Iceberg sink

`sql/03_sinks.sql` SHALL define an append-only Iceberg sink named `hot_engines_iceberg` whose source is `mv_hot_engines`. The sink targets a table in the local Iceberg catalog (e.g. `default.hot_engines`). Its column schema SHALL mirror `mv_hot_engines` — `vehicle_id`, `window_start`, `window_end`, `avg_engine_temperature`, `avg_rpm`.

#### Scenario: Sink DDL applies and is listed

- **WHEN** `sql/03_sinks.sql` is applied to a fresh RisingWave after `01_source.sql` and `02_analytics.sql`
- **THEN** the sink `hot_engines_iceberg` is created without error
- **AND** `SHOW SINKS` lists `hot_engines_iceberg`

#### Scenario: Hot-engine rows are captured at emit time

- **WHEN** a `(vehicle_id, window_start)` row appears in `mv_hot_engines` because its `avg_engine_temperature > 230`
- **THEN** that row is appended to the Iceberg `hot_engines` table the next time the sink commits
- **AND** the row contains `vehicle_id`, `window_start`, `window_end`, `avg_engine_temperature`, `avg_rpm` matching the upstream MV row

#### Scenario: Iceberg row survives MV eviction

- **WHEN** an `mv_hot_engines` row is evicted because its `window_end` has aged past the 10-minute upstream bound
- **THEN** the corresponding row in the Iceberg `hot_engines` table is still present
- **AND** the Iceberg table accumulates a complete append-only history of hot-engine alerts for as long as the stack runs

### Requirement: Iceberg table schemas mirror their upstream

For each of the three sinks, the Iceberg table's column names and column types SHALL match the upstream source or materialized view they are sinking from. No projection, renaming, or type coercion is applied beyond what RisingWave's Iceberg sink connector requires for type compatibility.

#### Scenario: Raw table schema matches the source

- **WHEN** a reader inspects the schema of the Iceberg `machinery_raw` table (e.g. via the catalog REST API or an Iceberg-aware client)
- **THEN** the schema contains the same column names as the `machinery` source
- **AND** integer-typed source columns map to an Iceberg integer type

#### Scenario: Aggregate table schema matches the closed-window MV

- **WHEN** a reader inspects the schema of the Iceberg `vehicle_metrics_1m` table
- **THEN** the columns are exactly `vehicle_id`, `window_start`, `window_end`, `avg_engine_temperature`, `avg_rpm`, `sample_count`
- **AND** `avg_engine_temperature` and `avg_rpm` are floating-point types

#### Scenario: Hot-engine table schema matches its MV

- **WHEN** a reader inspects the schema of the Iceberg `hot_engines` table
- **THEN** the columns are exactly `vehicle_id`, `window_start`, `window_end`, `avg_engine_temperature`, `avg_rpm`

### Requirement: Three-file SQL bring-up flow

The analytics + sink layer of the demo SHALL come up by applying exactly three SQL files in order against a single-node RisingWave: `sql/01_source.sql`, then `sql/02_analytics.sql`, then `sql/03_sinks.sql`. No additional sessions, configuration files, or undocumented commands SHALL be required between them.

#### Scenario: Three files apply on a fresh stack

- **WHEN** a user follows the README "Wire up RisingWave" section against a stack that was just brought up with `docker compose up -d` and the warehouse bootstrap completed
- **THEN** all three SQL files apply in order without error
- **AND** the source, both materialized views, and all three sinks are present afterwards

#### Scenario: Sinks file is independent of analytics file

- **WHEN** a reviewer reads `sql/03_sinks.sql`
- **THEN** it contains only `CREATE SINK` statements (no DDL changes to existing sources or MVs)
- **AND** it does not modify or replace anything created by `sql/01_source.sql` or `sql/02_analytics.sql`

### Requirement: Verification flow documented in README

The README SHALL document the new Iceberg sinks alongside the existing components and SHALL describe how to verify that Parquet files are landing in the local object store. The documented verification SHALL work without any tools beyond `docker`, a browser, and (optionally) `mc` or an equivalent CLI run via `docker compose exec`.

#### Scenario: Stack table lists the new services

- **WHEN** a reader reads the README's stack/services table
- **THEN** the object store and Iceberg REST catalog services are listed with their host ports and roles
- **AND** the table is consistent with `docker compose config --services`

#### Scenario: README documents how to inspect Iceberg output

- **WHEN** a user follows the README's Iceberg verification section after the stack has been running long enough for at least one window to close
- **THEN** the user is directed to either the object store's web console or a `docker compose exec`-style CLI command
- **AND** following the instructions reveals at least one Parquet file under each of the `machinery_raw`, `vehicle_metrics_1m`, and `hot_engines` table prefixes

#### Scenario: README documents the new apply order

- **WHEN** a reader reads the README's "Wire up RisingWave" section
- **THEN** the documented apply order is `sql/01_source.sql`, then `sql/02_analytics.sql`, then `sql/03_sinks.sql`
- **AND** the inspection section mentions that Iceberg history outlives the 10-minute MV bound while MV queries do not
