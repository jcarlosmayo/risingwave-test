## Why

The repository ships a self-contained local playground (Redpanda + RisingWave + JR + Redpanda Console wired through one `docker-compose.yml`, plus two SQL files and a README) that has never been captured as a spec. A separate in-flight change (`bound-mv-retention-10m`) already references the playground's materialized views as if they exist, but there is no baseline capability describing the stack itself, the source contract, or the MV shapes the plan promises. This proposal establishes that baseline so future changes have a stable contract to extend or modify.

This proposal does not implement anything new — the artifacts described are already present on disk (`docker-compose.yml`, `jr/`, `sql/01_source.sql`, `sql/02_analytics.sql`, `README.md`). It records the contract those artifacts are meant to satisfy, per the plan in `i-would-like-to-partitioned-hartmanis.md`.

## What Changes

- Introduce a new `local-demo-stack` capability that describes the playground as user-visible behavior:
  - The four-service compose topology and the host-visible endpoints it exposes.
  - The Redpanda dual-listener contract (`PLAINTEXT://redpanda:29092` for in-network, `OUTSIDE://localhost:9092` for the host).
  - The JR producer's topic, template, and pacing.
  - The `machinery` Kafka source schema and ingest semantics.
  - The two materialized views (`mv_vehicle_metrics_1m`, `mv_hot_engines`) at the level of column shape and aggregation semantics — without committing to a retention horizon (that belongs to `streaming-analytics`).
  - The expected `docker compose up -d` → connect → apply SQL → inspect MVs flow.

## Assumptions

- Image tags are pinned (not `latest`) so the playground is reproducible. The pinned versions in the spec — `redpandadata/redpanda:v26.1.6`, `risingwavelabs/risingwave:v2.8.2`, `ghcr.io/jrnd-io/jr:v0.4.0`, `redpandadata/console:v3.7.2` — match the broker/server versions reported by the images currently cached locally; the Console tag is the latest stable upstream release as of 2026-04-30 (published 2026-04-29).
- Redpanda Console is canonically published on host port `8082` (as wired in the existing `docker-compose.yml` and README). Any earlier plan text referencing `8080` on the host is treated as a drafting error in the plan, not as the canonical contract.
- The `streaming-analytics` capability owned by the in-flight `bound-mv-retention-10m` change is responsible for retention behavior and watermark semantics. This proposal stops short of those concerns to avoid double-ownership and does not modify or merge that capability.

## Impact

- Affected capabilities: new `local-demo-stack` only. No existing specs exist, so nothing is modified or removed.
- No code changes are required by the spec content itself: the demo artifacts (`docker-compose.yml`, `jr/`, `sql/`, `README.md`) already match the spec, with the single exception of pinned image tags — the implementation step is to swap `:latest` for the pinned versions in `docker-compose.yml`. After this change archives, future proposals (including `bound-mv-retention-10m`) can reference `local-demo-stack` requirements as the baseline they extend.
- Open follow-ups for the user, not blocking this proposal:
  - Confirm the JR `fleet_mgmt_sensors` template's emitted JSON field names match the SQL source columns (`vehicle_id`, `engine_temperature`, `average_rpm`) on the pinned JR image; if they differ, an MV change will be needed.
