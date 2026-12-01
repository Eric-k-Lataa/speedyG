// tests/logger_test.rs
use speedyG::logger::EventLogger;
use std::fs;

#[test]
fn escribe_eventos_jsonl_con_correlacion_y_sin_secretos() {
    let dir = std::env::temp_dir().join(format!("speedyg_logger_test_{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);

    let logger = EventLogger::new(dir.to_str().unwrap()).expect("Debe crear EventLogger");
    let req_id = logger.next_request_id();

    logger.info(
        "request_received",
        Some(&req_id),
        None,
        "Solicitud recibida",
    );
    logger.info("job_queued", Some(&req_id), Some(7), "Trabajo #7 encolado");
    logger.info("job_started", None, Some(7), "Trabajo #7 iniciado");
    logger.warn(
        "job_escalation_sigkill",
        None,
        Some(7),
        "Trabajo #7 escalado a SIGKILL",
    );
    logger.info("job_finished", None, Some(7), "Trabajo #7 finalizado");

    let content = fs::read_to_string(logger.path()).expect("Debe leer events.jsonl");
    let lines: Vec<&str> = content.lines().collect();
    assert_eq!(lines.len(), 5);

    for line in &lines {
        let parsed: serde_json::Value =
            serde_json::from_str(line).expect("Cada línea debe ser JSON válido");
        assert!(parsed.get("timestamp").is_some());
        assert!(parsed.get("level").is_some());
        assert!(parsed.get("event").is_some());
        assert!(parsed.get("message").is_some());
    }

    assert!(content.contains(&req_id));
    assert!(content.contains("\"job_id\":7"));
    assert!(!content.contains("tcp_allowlist"));

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn correlaciona_origen_solicitud_y_redacta_secretos() {
    let dir = std::env::temp_dir().join(format!("speedyg_logger_a3_16_{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);

    let logger = EventLogger::new(dir.to_str().unwrap()).expect("Debe crear EventLogger");
    let req_id = logger.next_request_id();
    let origin = "192.168.1.42";

    logger.warn_with_origin(
        "tcp_connection_rejected",
        None,
        Some("10.0.0.99"),
        None,
        "Conexión TCP rechazada desde IP no autorizada 10.0.0.99",
    );
    logger.info_with_origin(
        "request_received",
        Some(&req_id),
        Some(origin),
        None,
        "Solicitud recibida con SPEEDYG_TCP_ALLOWLIST=192.168.1.0/24 TOKEN=secreto123",
    );
    logger.info_with_origin(
        "job_queued",
        Some(&req_id),
        Some(origin),
        Some(12),
        "Trabajo #12 encolado",
    );
    logger.info_with_origin(
        "client_disconnected",
        Some(&req_id),
        Some(origin),
        None,
        "Cliente desconectado",
    );

    let content = fs::read_to_string(logger.path()).expect("Debe leer events.jsonl");
    let lines: Vec<&str> = content.lines().collect();
    assert_eq!(lines.len(), 4);

    assert!(content.contains("\"client_ip\":\"192.168.1.42\""));
    assert!(content.contains("\"client_ip\":\"10.0.0.99\""));
    assert!(content.contains("\"event\":\"client_disconnected\""));
    assert!(content.contains("\"job_id\":12"));
    // RNF-15: nunca deben quedar secretos ni variables de entorno sin redactar
    assert!(!content.contains("secreto123"));
    assert!(!content.contains("192.168.1.0/24"));
    assert!(content.contains("[REDACTED]"));

    let _ = fs::remove_dir_all(&dir);
}
