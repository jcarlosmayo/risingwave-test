-- Internal: 1-minute tumbling window aggregation. EMIT ON WINDOW CLOSE
-- emits each window exactly once when the source watermark passes window_end
-- and releases per-window aggregator state. Kept as a separate MV because
-- RisingWave 2.x rejects WHERE/HAVING NOW()-INTERVAL filters in the same
-- statement as EMIT ON WINDOW CLOSE (strips the watermark column property).
CREATE MATERIALIZED VIEW IF NOT EXISTS mv_vehicle_metrics_1m_closed AS
SELECT
    vehicle_id,
    window_start,
    window_end,
    AVG(engine_temperature)::FLOAT AS avg_engine_temperature,
    AVG(average_rpm)::FLOAT       AS avg_rpm,
    COUNT(*)                      AS sample_count
FROM TUMBLE(machinery, _rw_kafka_timestamp, INTERVAL '1 minute')
GROUP BY vehicle_id, window_start, window_end
EMIT ON WINDOW CLOSE;

-- Public bounded view: only the most recent 10 minutes of closed windows.
-- The temporal filter on window_end is RisingWave's state-cleaning pattern;
-- rows older than the bound are evicted from MV state, not just hidden.
CREATE MATERIALIZED VIEW IF NOT EXISTS mv_vehicle_metrics_1m AS
SELECT *
FROM mv_vehicle_metrics_1m_closed
WHERE window_end >= NOW() - INTERVAL '10 minutes';

-- Rolling "hot engine" alert: any vehicle whose 1-minute average
-- engine temperature has crossed the 230 threshold.
CREATE MATERIALIZED VIEW IF NOT EXISTS mv_hot_engines AS
SELECT
    vehicle_id,
    window_start,
    window_end,
    avg_engine_temperature,
    avg_rpm
FROM mv_vehicle_metrics_1m
WHERE avg_engine_temperature > 230;

-- Inspect the latest per-vehicle metrics.
SELECT *
FROM mv_vehicle_metrics_1m
ORDER BY window_start DESC
LIMIT 10;
