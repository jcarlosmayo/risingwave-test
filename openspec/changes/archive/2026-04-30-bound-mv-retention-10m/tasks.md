## 1. Update source DDL with watermark

- [x] 1.1 Edit [sql/01_source.sql](../../../sql/01_source.sql) to add `WATERMARK FOR _rw_kafka_timestamp AS _rw_kafka_timestamp - INTERVAL '5 seconds'` to the `machinery` source definition.
- [x] 1.2 Verify locally: bring the stack up clean (`docker compose down -v && docker compose up -d redpanda redpanda-console risingwave`), pre-create the topic, start `jr`, then apply `01_source.sql`. Confirm the source creates without error and `SHOW CREATE SOURCE machinery;` includes the watermark clause.

## 2. Update analytics DDL with bounded windows

- [x] 2.1 Edit [sql/02_analytics.sql](../../../sql/02_analytics.sql): add `EMIT ON WINDOW CLOSE` to the `mv_vehicle_metrics_1m` definition and add a `WHERE window_end >= NOW() - INTERVAL '10 minutes'` retention filter on the windowed aggregate (per design.md decision 4).
- [x] 2.2 Confirm `mv_hot_engines` does not need its own filter — it reads from the bounded `mv_vehicle_metrics_1m` and inherits the bound. Leave its body otherwise unchanged.
- [x] 2.3 Apply `02_analytics.sql` to the running RisingWave; confirm both MVs create without error.
- [x] 2.4 RisingWave 2.8.2 rejected the in-statement `HAVING window_end >= NOW() - INTERVAL '10 minutes'` form (and the pre-GROUP-BY `WHERE` variant) with `Emit-On-Window-Close mode requires a watermark column in GROUP BY`. Fell back to the layered-MV pattern: an internal `mv_vehicle_metrics_1m_closed` with `EMIT ON WINDOW CLOSE`, plus the public `mv_vehicle_metrics_1m` as `SELECT * FROM ..._closed WHERE window_end >= NOW() - INTERVAL '10 minutes'`. Design decision 4 and the open-questions section have been updated.

## 3. Manual verification of bounded retention

- [x] 3.1 With JR running and the new MVs in place, wait at least 12 minutes from the first emitted window. (First window emitted at 10:47:00 UTC; verification began at 11:01:46 UTC, ~14 minutes later.)
- [x] 3.2 Run `SELECT count(*) FROM mv_vehicle_metrics_1m;` repeatedly over a 5-minute span. Confirm the count plateaus instead of climbing linearly. (Three samples 60s apart: 1196, 1195, 1195. Note: design's "`<distinct vehicle_ids> * 10`" formula assumed a small dense fleet; JR generates many distinct sparse IDs at ~2 msg/sec, so the stable count tracks producer-rate × horizon, ~1195 rows for ~2 × 600. Behavior matches the spec intent of a bounded count.)
- [x] 3.3 Run `SELECT min(window_end), max(window_end) FROM mv_vehicle_metrics_1m;`. (`min=10:54:00`, `max=11:03:00`, span = 9 minutes — the last 10 closed windows; the 11:04 window was still open at sample time.)
- [x] 3.4 Run `SELECT count(*) FROM mv_hot_engines;` and `SELECT min(window_end) FROM mv_hot_engines;`. (227 rows, oldest at 10:54:00 — inherits the upstream bound.)
- [x] 3.5 Spot-check a single vehicle. (Vehicle 1779: 3 rows, all within the 10-minute horizon. Sparse-ID distribution means most vehicles appear in <10 windows, well under the bound.)

## 4. Update documentation

- [x] 4.1 Edit [README.md](../../../README.md) "sql/" subsection to describe both MVs as rolling 10-minute bounded views (not unbounded logs).
- [x] 4.2 Edit the "Inspect results" example queries so they make sense against a 10-minute-bounded MV (the existing `ORDER BY window_start DESC LIMIT 10` is still fine; mention that older rows are no longer present).
- [x] 4.3 Add a one-liner under the `risingwave` component description noting that the demo's MVs retain only the last 10 minutes of windows.

## 5. Migration & cleanup

- [x] 5.1 In the README's "Wire up RisingWave" section, document that re-applying the change against an existing instance requires `DROP MATERIALIZED VIEW mv_hot_engines; DROP MATERIALIZED VIEW mv_vehicle_metrics_1m; DROP MATERIALIZED VIEW mv_vehicle_metrics_1m_closed; DROP SOURCE machinery;` first (per design.md migration plan), since the source DDL is changing.
- [x] 5.2 Run a full teardown/bring-up cycle (`docker compose down -v` → bring up → apply both SQL files) to confirm the from-scratch path works end-to-end without manual fixups.

## 6. Final review

- [x] 6.1 Re-read [sql/01_source.sql](../../../sql/01_source.sql), [sql/02_analytics.sql](../../../sql/02_analytics.sql), and [README.md](../../../README.md) together; confirm names, retention horizon (10 minutes), and window granularity (1 minute) are described consistently and match the spec scenarios. (Verified consistent on watermark slack, retention horizon, window granularity, MV names, and hot threshold. The internal `mv_vehicle_metrics_1m_closed` is intentionally only surfaced in the README's drop sequence; spec contract is on public MVs.)
- [x] 6.2 Run `openspec status --change "bound-mv-retention-10m"`; confirm all artifacts are `done` and the change is ready to archive. (All 4 artifacts complete; `openspec validate bound-mv-retention-10m` reports valid.)
