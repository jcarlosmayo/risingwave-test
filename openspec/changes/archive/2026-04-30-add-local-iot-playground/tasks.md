## 1. Reconcile spec with on-disk artifacts (already aligned)

- [x] 1.1 `docker-compose.yml` defines exactly the four services `redpanda`, `redpanda-console`, `risingwave`, `jr` with `depends_on … service_healthy` for the three dependents — matches the topology requirement.
- [x] 1.2 `redpanda` advertises `PLAINTEXT://redpanda:29092` and `OUTSIDE://localhost:9092` and exposes host ports `9092` and `9644` — matches the dual-listener requirement.
- [x] 1.3 `redpanda-console` is mapped `8082:8080` and reads `KAFKA_BROKERS: redpanda:29092` — matches the new Console host-endpoint requirement.
- [x] 1.4 `risingwave` runs `single_node` and exposes host ports `4566` and `5691` — matches the Postgres-endpoint requirement.
- [x] 1.5 `jr` runs `fleet_mgmt_sensors` against topic `machinery` at `-f 500ms` (~2 msg/sec) — matches the JR producer requirement.
- [x] 1.6 `sql/01_source.sql` defines `CREATE SOURCE machinery` with the three INT columns, `redpanda:29092`, `FORMAT PLAIN ENCODE JSON`, `scan.startup.mode = 'earliest'` — matches the source requirement.
- [x] 1.7 `sql/02_analytics.sql` defines `mv_vehicle_metrics_1m` (1-min tumbling window over `_rw_kafka_timestamp`) and `mv_hot_engines` (filter `> 230`) — matches both MV requirements.
- [x] 1.8 `README.md` documents the bring-up flow, points users at `http://localhost:8082`, and walks through applying the SQL files and inspecting the MVs — matches the verification-flow requirement.

## 2. Pin image tags in docker-compose.yml (todo)

- [x] 2.1 Replace `redpandadata/redpanda:latest` with `redpandadata/redpanda:v26.1.6`.
- [x] 2.2 Replace `risingwavelabs/risingwave:latest` with `risingwavelabs/risingwave:v2.8.2`.
- [x] 2.3 Replace `ghcr.io/jrnd-io/jr:latest` with `ghcr.io/jrnd-io/jr:v0.4.0`.
- [x] 2.4 Replace `redpandadata/console:latest` with `redpandadata/console:v3.7.2`.
- [x] 2.5 Run `docker compose pull && docker compose up -d` from a clean slate to confirm the pinned tags resolve and the stack still reaches a healthy state.

## 3. Confirm JR field-name alignment (todo)

- [x] 3.1 With the pinned `ghcr.io/jrnd-io/jr:v0.4.0` image running, inspect a sample message in Redpanda Console and capture the actual JSON keys emitted by `fleet_mgmt_sensors`.
- [x] 3.2 If the keys differ from `vehicle_id`, `engine_temperature`, `average_rpm`, file a follow-up change to either rename source columns or adjust the JR template — do not silently patch this baseline.

## 4. Validate and archive (partly done)

- [x] 4.1 `openspec validate add-local-iot-playground --strict` passes.
- [x] 4.2 Once `bound-mv-retention-10m` is also ready, archive this baseline first so the retention change has a `local-demo-stack` capability to extend.
