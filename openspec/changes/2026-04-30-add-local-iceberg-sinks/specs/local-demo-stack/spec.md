## MODIFIED Requirements

### Requirement: Four-service topology

The compose stack SHALL include the four core services `redpanda`, `redpanda-console`, `risingwave`, and `jr`, each fulfilling the role described elsewhere in this spec, and SHALL declare service dependencies so dependents wait for `redpanda` to be healthy before starting. Additional optional services (for example, a local object store, a local Iceberg REST catalog, or one-shot bootstrap containers introduced by other capabilities) MAY coexist alongside the four core services in the same `docker-compose.yml`; their presence MUST NOT alter the role, addressing, healthcheck, or startup-ordering contract of the four core services.

#### Scenario: Core services are present

- **WHEN** a user inspects `docker compose config --services`
- **THEN** the listed services include `redpanda`, `redpanda-console`, `risingwave`, and `jr` as a subset
- **AND** each of those four services plays the role defined in this spec (broker, console, streaming engine, data generator)

#### Scenario: Dependents wait for the broker

- **WHEN** the stack is brought up cold
- **THEN** `redpanda-console`, `risingwave`, and `jr` only start after `redpanda` reports a healthy state via its healthcheck
- **AND** this ordering holds regardless of any additional optional services declared in the same compose file

#### Scenario: Optional services do not displace the core four

- **WHEN** another capability adds optional services (e.g., an object store or catalog) to the compose file
- **THEN** the four core services remain declared with their original names and roles
- **AND** removing the optional services from the compose file leaves a stack that still satisfies every other requirement in this spec
