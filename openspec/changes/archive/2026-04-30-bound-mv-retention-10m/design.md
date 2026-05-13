## Context

The RisingWave demo computes two MVs over the `machinery` Kafka topic ([sql/02_analytics.sql](../../../sql/02_analytics.sql)):

- `mv_vehicle_metrics_1m` — 1-minute tumbling averages of `engine_temperature` and `average_rpm` per `vehicle_id`.
- `mv_hot_engines` — vehicles whose 1-minute average temperature has crossed 230.

Today the windowed aggregation has no watermark, no `EMIT ON WINDOW CLOSE`, and no retention bound. Each closed window's row remains in MV state forever and the aggregator may continue to update old windows on late arrivals. With JR producing ~2 msg/sec, state grows at roughly one row per vehicle per minute indefinitely. For a single-node demo container that's fine for an hour; for any longer-running demo it's wasteful and confusing — `SELECT * ... ORDER BY window_start DESC LIMIT 10` is the only sensible query because of the unbounded backlog.

The `machinery` source is bound to `_rw_kafka_timestamp` (Kafka ingest time), the only event-time-ish field available, since the JR payload itself carries no timestamp.

## Goals / Non-Goals

**Goals:**
- Bound MV state to ~10 minutes of recent windows so the demo doesn't accumulate forever.
- Make per-window results final (no late-update flicker) by closing windows on watermark.
- Keep the demo single-file (everything still expressible in [sql/02_analytics.sql](../../../sql/02_analytics.sql)) and runnable against the existing `risingwavelabs/risingwave:latest` `single_node` image.

**Non-Goals:**
- Changing the window granularity itself — the per-vehicle aggregation stays at 1-minute tumbling. The "10 minutes" is the retention horizon, not the window size.
- Adding a separate retention layer (timescale-style chunks, external archival).
- Backfilling history or materializing a longer warm cache — once a row ages past 10 minutes, it's gone.
- Touching the Kafka source schema, JR producer, or container topology.

## Decisions

### 1. Use Kafka ingest time as event time (no payload timestamp)

The JR `fleet_mgmt_sensors` payload carries only `vehicle_id`, `engine_temperature`, `average_rpm`. There is no producer-side event time. We will continue to use `_rw_kafka_timestamp` (the column already used in the existing TUMBLE call) as the event-time column for both the watermark and the tumbling window.

Alternative considered: synthesize an event time from JR (e.g. add `ts` to the template). Rejected — out of scope; keeps the change to SQL only.

### 2. Add a watermark on the source, not on a downstream view

We will add `WATERMARK FOR _rw_kafka_timestamp AS _rw_kafka_timestamp - INTERVAL '5 seconds'` to the `machinery` source in [sql/01_source.sql](../../../sql/01_source.sql). Watermarks must originate at a source/table to drive downstream window-close and state-cleaning, so a downstream-only watermark is not an option in RisingWave.

The 5-second slack absorbs Kafka ingest-time jitter (single-broker dev cluster, but CI/laptop clocks still wobble) without delaying window close meaningfully.

### 3. Use `EMIT ON WINDOW CLOSE` on the tumbling aggregation

`mv_vehicle_metrics_1m` becomes:

```sql
CREATE MATERIALIZED VIEW mv_vehicle_metrics_1m AS
SELECT vehicle_id, window_start, window_end, ...
FROM TUMBLE(machinery, _rw_kafka_timestamp, INTERVAL '1 minute')
GROUP BY vehicle_id, window_start, window_end
EMIT ON WINDOW CLOSE;
```

This means each window's result is emitted exactly once when the watermark passes `window_end`, and the per-window aggregator state is released. Without this, the aggregator has to keep every open window in state in case a late record arrives.

Alternative considered: leave it as the default `EMIT ON UPDATE` and rely on a downstream filter to hide old rows. Rejected — that does not release aggregator state, only hides rows at query time.

### 4. Enforce the 10-minute retention via a temporal filter, layered as a downstream MV

To actually drop closed windows older than 10 minutes from MV state, we add a temporal filter `WHERE window_end >= NOW() - INTERVAL '10 minutes'` to a downstream materialized view. RisingWave's state-cleaning operator recognizes this pattern (predicate of the form `<watermark_col> >= NOW() - INTERVAL '<n>'`) and uses it to evict rows whose retention has expired.

We initially attempted to put the temporal filter in the same statement as the windowed aggregation (`HAVING window_end >= NOW() - INTERVAL '10 minutes'` after the GROUP BY, or as a `WHERE` between TUMBLE and GROUP BY). RisingWave 2.8.2 rejects both forms with `Emit-On-Window-Close mode requires a watermark column in GROUP BY` — adding a `NOW()`-based predicate alongside `EMIT ON WINDOW CLOSE` strips the watermark-column property from TUMBLE's `window_start`/`window_end` outputs, so the planner no longer sees a watermark column in GROUP BY.

The working layout, therefore, is two stacked MVs:

1. `mv_vehicle_metrics_1m_closed` — `TUMBLE(...) GROUP BY ... EMIT ON WINDOW CLOSE` with no temporal filter. Per-window aggregator state is released on window close. The result table itself is unbounded but only carries one row per `(vehicle_id, window_start)`.
2. `mv_vehicle_metrics_1m` — `SELECT * FROM mv_vehicle_metrics_1m_closed WHERE window_end >= NOW() - INTERVAL '10 minutes'`. This is the public, bounded view; its state is pruned by the state-cleaning operator.

`mv_hot_engines` reads from `mv_vehicle_metrics_1m` (the bounded one), so it inherits the bound automatically — no second filter needed.

Alternative considered: putting the filter in `mv_hot_engines` only. Rejected — `mv_vehicle_metrics_1m` would still grow unboundedly, defeating the purpose.

Alternative considered: collapse into a single statement with `HAVING` or pre-GROUP-BY `WHERE`. Rejected — empirically rejected by RisingWave 2.8.2 (see above).

Alternative considered: a `retention_seconds` table option. Rejected — `retention_seconds` is a table/source option for raw event retention, not a materialized-view retention bound. It does not apply to the aggregated rows we want to evict.

### 5. Keep the `_1m` name; do not rename to `_10m`

The window granularity is still 1 minute; only the retention horizon is 10 minutes. Renaming to `_10m` would mislead callers into expecting 10-minute averages. The 10-minute horizon is documented in the README and is implicit in the temporal filter, not the name.

## Risks / Trade-offs

- **Watermark idleness when JR is paused** → If the producer stops, no new ingest timestamps arrive, the watermark stalls, and windows never close. Mitigation: documented in the README — windows close as new data arrives; for a paused demo the last ~5s of windows simply stay open. Acceptable for a local playground.
- **Late records past the 5-second slack get dropped** → Kafka ingest time is monotonic per partition (single-partition topic here), so out-of-order arrival is essentially zero. 5 seconds is overkill but cheap.
- **Existing client code relying on historical rows breaks** → This is the **BREAKING** call-out from the proposal. Anything that previously read rows older than 10 minutes from `mv_vehicle_metrics_1m` will return empty. Mitigation: README inspection examples updated; no other in-repo callers exist.
- **`NOW() - INTERVAL` retention semantics depend on RisingWave version** → `risingwavelabs/risingwave:latest` is pinned to a moving tag. If a future image changes the temporal-filter eviction behavior, retention may degrade silently. Mitigation: cover with a manual verification step in `tasks.md` (insert events, advance time, confirm row count drops).

## Migration Plan

The MVs are demo state, not production data. Migration is destructive and trivial:

1. `DROP MATERIALIZED VIEW IF EXISTS mv_hot_engines;` (depends on `mv_vehicle_metrics_1m`, must drop first).
2. `DROP MATERIALIZED VIEW IF EXISTS mv_vehicle_metrics_1m;`
3. `DROP MATERIALIZED VIEW IF EXISTS mv_vehicle_metrics_1m_closed;` (the new internal intermediate; only needed when migrating from a prior layered version).
4. `DROP SOURCE IF EXISTS machinery;` — required because we're adding a `WATERMARK FOR` clause to the source DDL.
5. Re-run [sql/01_source.sql](../../../sql/01_source.sql) and [sql/02_analytics.sql](../../../sql/02_analytics.sql) with the new definitions.
6. Confirm via `SELECT count(*) FROM mv_vehicle_metrics_1m;` after >10 minutes of producer traffic that the count stabilizes near `(num_vehicles * 10)` rather than growing.

Rollback: `git revert` the SQL changes and re-run the same DROP/CREATE sequence. No external state to restore.

## Open Questions

- ~~Exact syntax of the temporal-filter retention pattern in the pinned `risingwavelabs/risingwave:latest` build~~ — **resolved** during implementation against `risingwavelabs/risingwave:v2.8.2`. Single-statement `HAVING` and pre-GROUP-BY `WHERE` forms are both rejected when combined with `EMIT ON WINDOW CLOSE`. The working pattern is a layered downstream MV with `WHERE window_end >= NOW() - INTERVAL '10 minutes'`. See decision 4.
- Whether the 5-second watermark slack should be smaller (1s) given the single-partition, single-broker dev setup. Defer to a follow-up if late-arrival drops are observed.
