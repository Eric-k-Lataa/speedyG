// tests/protocol_test.rs
use serde_json::Value;
use speedyG::protocol::{
    attach_version_header, parse_and_validate_header, ProtocolVersion, SERVER_MAJOR, SERVER_MINOR,
};

fn json_msg(version: &str, command: &str) -> String {
    serde_json::json!({
        "version": version,
        "command": command,
    })
    .to_string()
}

#[test]
fn attaches_current_version_header_to_payload() {
    let framed = attach_version_header("health");
    let parsed: Value = serde_json::from_str(&framed).expect("debe producir JSON válido");

    assert_eq!(
        parsed["version"].as_str(),
        Some(format!("{}.{}", SERVER_MAJOR, SERVER_MINOR).as_str())
    );
    assert_eq!(parsed["command"].as_str(), Some("health"));
}

#[test]
fn accepts_exact_current_version_and_extracts_payload() {
    let framed = attach_version_header("status 1");
    let payload = parse_and_validate_header(&framed).expect("debe aceptar la versión actual");
    assert_eq!(payload, "status 1");
}

#[test]
fn accepts_compatible_earlier_minor_version() {
    let older_minor = SERVER_MINOR.saturating_sub(1);
    let ver = format!("{}.{}", SERVER_MAJOR, older_minor);
    let line = json_msg(&ver, "sleep 2");

    let payload = parse_and_validate_header(&line).expect("debe aceptar versión menor compatible");
    assert_eq!(payload, "sleep 2");
}

#[test]
fn rejects_incompatible_major_version_with_supported_info() {
    let incompatible_major = SERVER_MAJOR + 1;
    let ver = format!("{}.0", incompatible_major);
    let line = json_msg(&ver, "health");

    let err = parse_and_validate_header(&line).expect_err("debe rechazar versión mayor distinta");
    assert!(
        err.contains(&SERVER_MAJOR.to_string()),
        "el error debe indicar la versión soportada; mensaje: {}",
        err
    );
}

#[test]
fn rejects_newer_unsupported_minor_version() {
    let newer_minor = SERVER_MINOR + 1;
    let ver = format!("{}.{}", SERVER_MAJOR, newer_minor);
    let line = json_msg(&ver, "health");

    let err = parse_and_validate_header(&line).expect_err("debe rechazar versión menor superior");
    assert!(
        err.contains(&format!("{}.{}", SERVER_MAJOR, SERVER_MINOR)),
        "el error debe indicar el rango/versión soportada; mensaje: {}",
        err
    );
}

#[test]
fn rejects_malformed_or_missing_header() {
    assert!(parse_and_validate_header("health").is_err());
    assert!(parse_and_validate_header("v=1.0|health").is_err());
    assert!(parse_and_validate_header("{}").is_err());
    assert!(parse_and_validate_header(&json_msg("1.0", "")).is_ok());
    assert!(parse_and_validate_header(&json_msg("v1", "health")).is_err());
    assert!(parse_and_validate_header(&json_msg("abc", "health")).is_err());

    assert_eq!(
        ProtocolVersion::parse("v1").unwrap_err(),
        "Versión incompatible 'v1': se esperaba formato <major>.<minor>"
    );
}
