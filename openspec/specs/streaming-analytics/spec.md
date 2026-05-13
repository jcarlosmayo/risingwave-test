# streaming-analytics Specification

## Purpose
TBD - created by archiving change bound-mv-retention-10m. Update Purpose after archive.
## Requirements
### Requirement: Watermarked machinery source

The `machinery` source SHALL declare a watermark on `_rw_kafka_timestamp` so that downstream windowed materialized views can close their windows and release per-window state.

#### Scenario: Source DDL declares a watermark

- **WHEN** `sql/01_source.sql` is applied to a fresh RisingWave instance
- **THEN** the `machinery` source DDL includes a `WATERMARK FOR _rw_kafka_timestamp AS _rw_kafka_timestamp - INTERVAL '5 seconds'` clause
- **AND** `SHOW CREATE SOURCE machinery` returns a definition containing that watermark expression

#### Scenario: Watermark advances with ingest

- **WHEN** JR has been producing into the `machinery` topic for at least one minute
- **THEN** the watermark on `machinery` is no more than ~5 seconds behind the latest `_rw_kafka_timestamp` observed in the topic

### Requirement: Bounded 1-minute vehicle metrics MV

The `mv_vehicle_metrics_1m` materialized view SHALL aggregate engine telemetry into 1-minute tumbling windows per `vehicle_id`, emit each window's row exactly once on window close, and retain only rows whose `window_end` falls within the most recent 10 minutes.

#### Scenario: Window granularity unchanged

- **WHEN** a user queries `SELECT window_end - window_start FROM mv_vehicle_metrics_1m LIMIT 1`
- **THEN** the result is `00:01:00` (one minute)

#### Scenario: Each window is emitted once on close

- **WHEN** a 1-minute window has been open and the source watermark advances past `window_end`
- **THEN** exactly one row appears in `mv_vehicle_metrics_1m` for that `(vehicle_id, window_start)` pair
- **AND** the row is not subsequently updated by late records older than the 5-second watermark slack

#### Scenario: Rows older than 10 minutes are evicted

- **WHEN** the source watermark has advanced more than 10 minutes past a row's `window_end`
- **THEN** that row is no longer present in `mv_vehicle_metrics_1m`
- **AND** `SELECT count(*) FROM mv_vehicle_metrics_1m` stabilizes at approximately `<distinct vehicle_ids> * 10` once the demo has been running for >10 minutes

#### Scenario: Aggregations cover the same fields as before

- **WHEN** a row is read from `mv_vehicle_metrics_1m`
- **THEN** it contains `vehicle_id`, `window_start`, `window_end`, `avg_engine_temperature` (FLOAT), `avg_rpm` (FLOAT), and `sample_count`

### Requirement: Hot-engine alert MV inherits the 10-minute bound

The `mv_hot_engines` materialized view SHALL flag any `(vehicle_id, window_start)` from `mv_vehicle_metrics_1m` whose `avg_engine_temperature > 230`, and SHALL only contain rows whose `window_end` is within the same 10-minute retention horizon as its upstream MV.

#### Scenario: Threshold semantics unchanged

- **WHEN** `mv_vehicle_metrics_1m` contains a row with `avg_engine_temperature = 231`
- **THEN** that row appears in `mv_hot_engines`

- **WHEN** `mv_vehicle_metrics_1m` contains a row with `avg_engine_temperature = 230`
- **THEN** that row does not appear in `mv_hot_engines`

#### Scenario: Alert rows age out with the upstream MV

- **WHEN** a row is evicted from `mv_vehicle_metrics_1m` due to the 10-minute retention bound
- **THEN** the corresponding row in `mv_hot_engines` (if any) is also no longer present

### Requirement: SQL setup remains a two-file flow

Bringing up the analytics layer SHALL still consist of running [sql/01_source.sql](../../../../sql/01_source.sql) followed by [sql/02_analytics.sql](../../../../sql/02_analytics.sql) against a single-node RisingWave, with no additional commands, sessions, or configuration files.

#### Scenario: Fresh demo bring-up

- **WHEN** a user follows the README "Wire up RisingWave" steps against a fresh `risingwavelabs/risingwave:latest single_node` container
- **THEN** both SQL files apply without error
- **AND** `mv_vehicle_metrics_1m` and `mv_hot_engines` are created with the bounded-retention behavior described above

### Requirement: README reflects bounded view semantics

The README SHALL describe `mv_vehicle_metrics_1m` and `mv_hot_engines` as rolling 10-minute views and SHALL not promise historical access beyond that horizon.

#### Scenario: Documentation is consistent with DDL

- **WHEN** a reader follows the "sql/" and "Inspect results" sections of the README
- **THEN** the description of each MV mentions the 10-minute retention horizon
- **AND** any sample queries can be run against an MV that holds at most ~10 minutes of windows

