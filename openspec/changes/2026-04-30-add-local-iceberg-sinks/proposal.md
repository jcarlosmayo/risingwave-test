## Why

The two existing materialized views (`mv_vehicle_metrics_1m`, `mv_hot_engines`) are deliberately bounded to a rolling 10-minute horizon — older rows are evicted from RisingWave state. That is the right shape for a live operational dashboard but it means the demo has no durable history: nothing on disk survives the next watermark advance, and nothing on disk survives `docker compose down -v`. Users have asked for a way to keep raw machinery telemetry and aggregated metrics past the 10-minute MV bound so they can replay, audit, or train against historical data. We also want the demo to exercise Iceberg as a sink target, since it is a common pattern when graduating from a streaming demo to a lakehouse.

The constraint is that the playground stays self-contained on a laptop: no AWS, no managed catalog, no external warehouse. The whole stack must continue to come up from `docker compose up -d` in the repo root.

## What Changes

- Add two new compose services to host a local Iceberg destination:
  - `rustfs` — single-node S3-compatible object store ([rustfs/rustfs](https://github.com/rustfs/rustfs), Apache 2.0 licensed, written in Rust), host port `9000` for the S3 API and `9001` for the web console.
  - `iceberg-rest` — local Iceberg REST catalog backed by RustFS, host port `8181`.
- Add a one-shot bootstrap step (compose service or documented `aws s3` / `mc` invocation against the RustFS S3 endpoint) that creates the bucket/warehouse the catalog points at, so that `iceberg-rest` and any sink can resolve the warehouse from a clean bring-up.
- Add a new SQL file `sql/03_sinks.sql` that creates three append-only RisingWave Iceberg sinks, all targeting the local catalog + RustFS warehouse:
  - `machinery_raw` — sinks every record from the `machinery` source. This is the durable raw log; the source itself is unbounded, so the sink captures the full topic history starting from the source's earliest-offset start.
  - `vehicle_metrics_1m_iceberg` — sinks the rows produced by `mv_vehicle_metrics_1m_closed` (the internal EMIT-ON-WINDOW-CLOSE MV from `02_analytics.sql`), NOT the public `mv_vehicle_metrics_1m`. We deliberately read from the unbounded closed-window MV rather than the 10-minute-bounded public view so that the Iceberg table accumulates a complete history of closed windows even after they have aged out of MV state.
  - `hot_engines_iceberg` — sinks rows from `mv_hot_engines`. Because the sink is append-only, each hot-engine row is captured in Iceberg the moment the upstream MV emits it; the row persists in Iceberg forever even after the bounded `mv_hot_engines` evicts it.
- Each Iceberg table's column schema mirrors its upstream (raw source columns, or the MV's projected columns).
- Update `README.md` to describe the new services, the three sinks, the bring-up sequence (now: `01_source.sql` → `02_analytics.sql` → `03_sinks.sql`), and how to verify Parquet files are landing in RustFS (e.g. via the RustFS console at `http://localhost:9001` or an `aws s3 ls` / `mc ls` equivalent).

## Non-goals

- No cloud-hosted catalog or S3 — local RustFS + local REST catalog only.
- No schema evolution demo. Iceberg tables are created with a fixed schema mirroring upstream.
- No compaction, snapshot expiration, or maintenance tuning. Files are written and left as-is.
- No external query engine (Trino, Spark, DuckDB) wired into compose. Iceberg is write-only from the demo's perspective; users can inspect the warehouse with whatever they have on the host. If RisingWave can read its own Iceberg sinks back via `CREATE SOURCE` trivially, that is fine to mention but not required.
- No changes to the existing `local-demo-stack` or `streaming-analytics` capabilities. Both remain valid as-is.
- No changes to `sql/01_source.sql` or `sql/02_analytics.sql`.

## Assumptions

- The pinned versions chosen for `rustfs` and `iceberg-rest` are concrete tags (no `:latest`) consistent with the rest of the stack. The exact tags are an implementation detail for `tasks.md`; the spec only requires that the tags be pinned. RustFS is currently at `v1.0.0-beta.1` (pre-1.0); this is acceptable for a local playground but means the implementer should be prepared to fall back to MinIO if a beta-stage S3 incompatibility blocks the Iceberg sink from writing successfully.
- RisingWave 2.8.2's Iceberg sink connector supports the REST catalog with S3-compatible warehouse storage. RustFS advertises 100% S3 compatibility for the API surface Iceberg writers use (PUT, GET, HEAD, multipart upload, list-with-prefix); this is assumed but not yet verified end-to-end. The sinks are append-only — `mv_vehicle_metrics_1m_closed` and `mv_hot_engines` only emit inserts in steady state (EMIT ON WINDOW CLOSE upstream), so append-only is sound for those. The `machinery` source is also append-only.
- The RustFS bucket / Iceberg warehouse path is created before `03_sinks.sql` runs. The implementer can choose the mechanism (init container, `aws s3 mb` / `mc mb` one-shot, or documented manual step) as long as a fresh `docker compose up -d` followed by the documented bring-up flow ends with files appearing in RustFS without manual fixups.
- The exact environment variable names RustFS uses for root credentials (its equivalent of `MINIO_ROOT_USER` / `MINIO_ROOT_PASSWORD`) are an implementation detail for `tasks.md`. The spec only requires that the configured credentials be the same on both the object store and the catalog/sink clients so that authentication succeeds.

## Impact

- Affected capabilities:
  - `iceberg-sink` (new) — adds the local object store, the local Iceberg REST catalog, the three append-only sinks, and the verification flow.
  - `local-demo-stack` (modified) — relaxes the "Four-service topology" requirement so that the four core services (`redpanda`, `redpanda-console`, `risingwave`, `jr`) MUST still be present and play their original roles, but additional optional services from other capabilities (the Iceberg ones here) may coexist. The "dependents wait for redpanda to be healthy" guarantee is preserved. No other requirement in `local-demo-stack` is touched. `streaming-analytics` is not modified.
- New compose services (`rustfs`, `iceberg-rest`, possibly a one-shot bootstrap) and a new SQL file (`sql/03_sinks.sql`).
- README gains a new section for the Iceberg sinks and verification flow.
- Disk footprint of `docker compose down -v` grows: RustFS data lives in a named volume that is wiped on `down -v`, consistent with the existing teardown contract.
