CREATE SOURCE IF NOT EXISTS machinery (
    vehicle_id INT,
    engine_temperature INT,
    average_rpm INT,
    WATERMARK FOR _rw_kafka_timestamp AS _rw_kafka_timestamp - INTERVAL '5 seconds'
)
WITH (
    connector = 'kafka',
    topic = 'machinery',
    properties.bootstrap.server = 'redpanda:29092',
    scan.startup.mode = 'earliest'
) FORMAT PLAIN ENCODE JSON;
