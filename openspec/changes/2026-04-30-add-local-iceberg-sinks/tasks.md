## 1. Add RustFS + Iceberg REST catalog to docker-compose.yml

- [x] 1.1 Add a `rustfs` service using a pinned `rustfs/rustfs:<tag>` image (current pinnable tag: `rustfs/rustfs:v1.0.0-beta.1`). Expose host ports `9000` (S3 API) and `9001` (web console). Confirm the exact env-var names RustFS uses for root credentials (the equivalent of MinIO's `MINIO_ROOT_USER` / `MINIO_ROOT_PASSWORD`) — these are not in the README excerpt; check the RustFS docs or container image. If RustFS only accepts the built-in defaults (`rustfsadmin` / `rustfsadmin`), document that in the compose comments. Persist data on a named volume (e.g. `rustfs-data`) so it survives container restarts but is wiped by `docker compose down -v`. Add a healthcheck that succeeds once the S3 endpoint is serving (e.g. `curl -f http://localhost:9000/minio/health/live` if RustFS implements it, otherwise a TCP check on `:9000`).
  - Resolved: env vars confirmed from upstream `rustfs/rustfs` docker-compose — `RUSTFS_VOLUMES`, `RUSTFS_ADDRESS`, `RUSTFS_CONSOLE_ADDRESS`, `RUSTFS_ACCESS_KEY`, `RUSTFS_SECRET_KEY`. Used the documented defaults (`rustfsadmin` / `rustfsadmin`).
  - Volume: single-disk layout `RUSTFS_VOLUMES=/data/rustfs0` mounted from named volume `rustfs-data`.
  - Healthcheck: curl-based probe of `http://localhost:9000/` or `:9001/` — succeeds if either endpoint responds. Assumes the rustfs image ships curl. **Open follow-up:** if curl is missing from the image at run time, the healthcheck will report unhealthy and `iceberg-rest` won't start (it depends on `rustfs: service_healthy`). First test of `docker compose up -d` will surface this; swap to a different probe (e.g. `wget -qO- http://localhost:9000/`) if needed.
- [x] 1.2 Add an `iceberg-rest` service using a pinned local REST catalog image (e.g. `tabulario/iceberg-rest:<tag>` or equivalent). Expose host port `8181`. Configure it to use RustFS as its warehouse with `s3a://<bucket>/warehouse` (or equivalent), endpoint override pointing at `http://rustfs:9000`, `path-style-access=true`, region set to a placeholder (e.g. `us-east-1` — required by the AWS SDK even when ignored), and the bucket credentials from step 1.1. Use `depends_on: { rustfs: { condition: service_healthy } }`.
  - Pinned `tabulario/iceberg-rest:1.6.0` (most recent stable on Docker Hub).
  - Warehouse `s3://warehouse/`; endpoint override `http://rustfs:9000`; `CATALOG_S3_PATH__STYLE__ACCESS=true`; region `us-east-1` placeholder; credentials match the rustfs root creds.
  - `docker compose config --services` lists all 6 services (`rustfs`, `iceberg-rest`, `redpanda`, `jr`, `redpanda-console`, `risingwave`); compose syntax validates.
- [ ] 1.3 Add a one-shot bootstrap step that creates the warehouse bucket in RustFS before any sink runs. Options:
  - a small `amazon/aws-cli:<tag>` init container with `depends_on: { rustfs: { condition: service_healthy } }` that runs `aws --endpoint-url http://rustfs:9000 s3 mb s3://<bucket>` + exits; OR
  - a `minio/mc:<tag>` init container that runs `mc alias set local http://rustfs:9000 ...` + `mc mb local/<bucket>` (mc is store-agnostic and works against any S3-compatible endpoint); OR
  - a documented host-side `aws s3` / `mc` command in the README run once after first bring-up.
  Pick one and pin its image tag. Verify the chosen client successfully creates the bucket against RustFS — this is the first concrete S3-compatibility checkpoint for the de-risking we accepted by choosing RustFS over MinIO.
- [ ] 1.4 Add `iceberg-rest` (and the bootstrap, if used) to RisingWave's `depends_on` so RisingWave only starts once the catalog is reachable, OR leave the dependency loose and rely on `03_sinks.sql` failing fast if applied too early — document whichever choice was made.
- [ ] 1.5 Verify with `docker compose config --services` that all original four services plus the new ones are listed, and `docker compose up -d` brings the whole stack to a healthy state on a clean host.

## 2. Author sql/03_sinks.sql

- [ ] 2.1 Create `sql/03_sinks.sql`.
- [ ] 2.2 Define `CREATE SINK machinery_raw FROM machinery` with `connector = 'iceberg'`, `type = 'append-only'`, REST catalog config pointing at `http://iceberg-rest:8181`, warehouse config pointing at the MinIO bucket, and the table named e.g. `default.machinery_raw`. Schema mirrors the `machinery` source columns (`vehicle_id INT`, `engine_temperature INT`, `average_rpm INT`) plus whichever event-time/timestamp column is appropriate (e.g. `_rw_kafka_timestamp`).
- [ ] 2.3 Define `CREATE SINK vehicle_metrics_1m_iceberg FROM mv_vehicle_metrics_1m_closed` (NOT `mv_vehicle_metrics_1m` — see proposal.md) with `type = 'append-only'`, table name e.g. `default.vehicle_metrics_1m`, schema mirroring `mv_vehicle_metrics_1m_closed` (`vehicle_id`, `window_start`, `window_end`, `avg_engine_temperature`, `avg_rpm`, `sample_count`).
- [ ] 2.4 Define `CREATE SINK hot_engines_iceberg FROM mv_hot_engines` with `type = 'append-only'`, table name e.g. `default.hot_engines`, schema mirroring `mv_hot_engines` (`vehicle_id`, `window_start`, `window_end`, `avg_engine_temperature`, `avg_rpm`).
- [ ] 2.5 Apply `sql/03_sinks.sql` against a fresh stack after `01_source.sql` and `02_analytics.sql`. Confirm all three sinks create without error and `SHOW SINKS` lists them.

## 3. Verify Iceberg files land in RustFS

- [ ] 3.1 Wait for at least one full minute window to close (so `mv_vehicle_metrics_1m_closed` has emitted rows).
- [ ] 3.2 Open the RustFS console at `http://localhost:9001`, sign in with the configured credentials (default `rustfsadmin` / `rustfsadmin` unless overridden in step 1.1), and confirm the warehouse bucket contains `machinery_raw/`, `vehicle_metrics_1m/`, and `hot_engines/` paths with `data/` subdirectories holding `.parquet` files and `metadata/` subdirectories holding Iceberg metadata JSON / manifest files.
- [ ] 3.3 Equivalent CLI check: run `aws --endpoint-url http://localhost:9000 s3 ls --recursive s3://<bucket>/` (or `mc ls --recursive <alias>/<bucket>` if `mc` was chosen for bootstrap) from the host and confirm the three table prefixes each show at least one Parquet data file.
- [ ] 3.4 Optional sanity check: at least one row in `machinery_raw` matches a row visible via `rpk topic consume machinery -n 1`, and at least one row in `vehicle_metrics_1m` corresponds to a `(vehicle_id, window_start)` that is or recently was in `mv_vehicle_metrics_1m`.
- [ ] 3.5 If any of the above fails with an S3-API error from RustFS (signature mismatch, unsupported multipart variant, etc.), this is the de-risking failure point we anticipated when choosing RustFS over MinIO. Capture the exact error and either (a) work around it in compose configuration if it's a known RustFS quirk, or (b) fall back to MinIO by swapping the `rustfs/rustfs` image for `minio/minio:<tag>` and adjusting env vars — the rest of the spec is store-agnostic and does not need to change.

## 4. Verify durability past the 10-minute MV bound

- [ ] 4.1 Let the stack run for >12 minutes after the first window close.
- [ ] 4.2 Confirm `mv_vehicle_metrics_1m` has plateaued at the bounded count (per `streaming-analytics` spec) but the Iceberg `vehicle_metrics_1m` table file count keeps growing.
- [ ] 4.3 Pick a `(vehicle_id, window_start)` that is no longer in `mv_vehicle_metrics_1m` (i.e. older than 10 minutes) and confirm its row is still present in the Iceberg `vehicle_metrics_1m` table (queried via whatever Iceberg-aware tool the user has on hand, or via a follow-up RisingWave `CREATE SOURCE` against the Iceberg table if that path works).

## 5. Update README

- [ ] 5.1 In the "Stack" table, add rows for `rustfs`, `iceberg-rest`, and (if used) the bootstrap service with their host ports and roles. Note that RustFS is the local S3-compatible object store (Apache 2.0, written in Rust) playing the role MinIO plays in many other Iceberg demos.
- [ ] 5.2 Add a new "iceberg sinks" subsection under "sql/" describing `sql/03_sinks.sql` and the three sink names + upstream relationships, including the deliberate choice to read `vehicle_metrics_1m_iceberg` from `mv_vehicle_metrics_1m_closed` rather than the bounded public MV.
- [ ] 5.3 Extend the "Wire up RisingWave" section so the documented apply order is `01_source.sql` → `02_analytics.sql` → `03_sinks.sql`.
- [ ] 5.4 Add an "Inspect Iceberg output" subsection pointing at the RustFS console (`http://localhost:9001`) and giving the `aws s3 ls --recursive --endpoint-url http://localhost:9000` (or `mc ls --recursive`) equivalent for headless verification.
- [ ] 5.5 Note in the teardown section that `docker compose down -v` also wipes the RustFS data volume, so any Iceberg history is lost on teardown — this is intentional for a playground.

## 6. Validate and hand off

- [ ] 6.1 `openspec validate add-local-iceberg-sinks --strict` passes (or whatever the change-id alias resolves to).
- [ ] 6.2 Confirm the existing `local-demo-stack` and `streaming-analytics` specs still validate untouched.
- [ ] 6.3 Hand off the proposal for review; implementation is out of scope for the authoring agent.
