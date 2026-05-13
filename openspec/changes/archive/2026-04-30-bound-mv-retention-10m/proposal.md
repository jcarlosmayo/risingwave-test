## Why

The current `mv_vehicle_metrics_1m` and `mv_hot_engines` materialized views accumulate one row per `(vehicle_id, window_start)` forever, so RisingWave state grows unbounded for what is meant to be a live operational dashboard. For this demo we only care about recent activity, so the MVs should keep a small bounded 10-minute retention window and discard older rows.

## What Changes

- **BREAKING** Bound `mv_vehicle_metrics_1m` to retain only the most recent 10 minutes of windows; older window rows are evicted from MV state.
- **BREAKING** Bound `mv_hot_engines` to the same 10-minute horizon so the alert view never holds historical alerts beyond the live window.
- Add a `WATERMARK` declaration to the `machinery` source so the windowed aggregation can close windows and drive state cleaning.
- Update `sql/02_analytics.sql` to express the bound via a state-cleaning temporal filter — implemented as a layered downstream MV (`mv_vehicle_metrics_1m_closed` with `EMIT ON WINDOW CLOSE`, then `mv_vehicle_metrics_1m` with `WHERE window_end >= NOW() - INTERVAL '10 minutes'`) because RisingWave 2.8.2 rejects the same predicate in the same statement as `EMIT ON WINDOW CLOSE`.
- Update `README.md` so the documented inspection queries and "Components" description reflect a rolling 10-minute view instead of an unbounded log.

## Capabilities

### New Capabilities
- `streaming-analytics`: Defines the bounded materialized-view contract for fleet machinery telemetry — what windows are computed, how long their state is retained, and which alerts are emitted.

### Modified Capabilities
<!-- None. There are no existing specs in openspec/specs/ to modify. -->

## Impact

- `sql/02_analytics.sql` — both `CREATE MATERIALIZED VIEW` statements gain a retention bound; consumers querying these MVs will only see the last 10 minutes of windows.
- `README.md` — the "sql/" section and the "Inspect results" examples need to describe the bounded view.
- Any client (psql, dashboards) that previously relied on historical rows will need to either query the MV within the 10-minute horizon or maintain their own history downstream.
- No changes to the Kafka source, JR producer, or container topology.
