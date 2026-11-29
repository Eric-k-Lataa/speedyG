// src/protocol.rs

// Encabezado de versión y validación de compatibilidad del protocolo

use serde::{Deserialize, Serialize};

pub const SERVER_MAJOR: u16 = 1;
pub const SERVER_MINOR: u16 = 0;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ProtocolVersion {
    pub major: u16,
    pub minor: u16,
}

impl ProtocolVersion {
    pub const fn new(major: u16, minor: u16) -> Self {
        Self { major, minor }
    }

    pub const fn current() -> Self {
        Self {
            major: SERVER_MAJOR,
            minor: SERVER_MINOR,
        }
    }

    pub fn parse(raw: &str) -> Result<Self, String> {
        let trimmed = raw.trim();
        let (major_str, minor_str) = trimmed.split_once('.').ok_or_else(|| {
            format!(
                "Versión incompatible '{}': se esperaba formato <major>.<minor>",
                trimmed
            )
        })?;

        let major = major_str
            .parse::<u16>()
            .map_err(|_| format!("Versión mayor incompatible en '{}'", trimmed))?;
        let minor = minor_str
            .parse::<u16>()
            .map_err(|_| format!("Versión menor incompatible en '{}'", trimmed))?;

        Ok(Self { major, minor })
    }
}

#[derive(Serialize, Deserialize)]
struct WireMessage<'a> {
    version: String,
    command: &'a str,
}

#[derive(Deserialize)]
struct IncomingWireMessage {
    version: String,
    command: String,
}

pub fn attach_version_header(payload: &str) -> String {
    let ver = ProtocolVersion::current();
    let msg = WireMessage {
        version: format!("{}.{}", ver.major, ver.minor),
        command: payload,
    };
    serde_json::to_string(&msg).unwrap_or_else(|_| payload.to_string())
}

pub fn parse_and_validate_header(line: &str) -> Result<String, String> {
    let parsed: IncomingWireMessage = serde_json::from_str(line.trim()).map_err(|e| {
        format!(
            "Mensaje JSON inválido o mal formado (se esperaba {{\"version\":\"<major>.<minor>\",\"command\":\"...\"}}): {}",
            e
        )
    })?;

    let req_ver = ProtocolVersion::parse(&parsed.version)?;
    let current = ProtocolVersion::current();

    if req_ver.major != current.major {
        return Err(format!(
            "Versión mayor de protocolo incompatible ({}.{}). Versiones soportadas: {}.x (actual {}.{})",
            req_ver.major, req_ver.minor, current.major, current.major, current.minor
        ));
    }

    if req_ver.minor > current.minor {
        return Err(format!(
            "Versión menor de protocolo no soportada ({}.{}). Versiones soportadas: {}.0..{}.{}",
            req_ver.major, req_ver.minor, current.major, current.major, current.minor
        ));
    }

    Ok(parsed.command)
}
