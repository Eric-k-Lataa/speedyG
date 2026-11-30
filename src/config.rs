// src/config.rs
// Configuración del servicio speedyG.
// Orden de precedencia (mayor -> menor):
// 1. Flags CLI
// 2. Variables de entorno SPEEDYG_*
// 3. Valores por defecto

use std::env;
use std::fmt;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use std::str::FromStr;

// -- Valores por defecto --
pub const DEFAULT_QUEUE_CAP: usize = 3;
pub const DEFAULT_SPEEDYG_SOCKET: &str = "/tmp/speedyg.sock";
pub const DEFAULT_SPEEDYG_MAX_CURRENT: usize = 3;
pub const DEFAULT_SPEEDYG_GRACE_MS: u64 = 5_000;
pub const DEFAULT_SPEEDYG_DATA_DIR: &str = "/tmp/speedyg-data";
pub const DEFAULT_MAX_MESSAGE_BYTES: usize = 65536;
pub const DEFAULT_MAX_ARGUMENTS: usize = 32;
pub const DEFAULT_MAX_ARGUMENT_BYTES: usize = 256;
pub const DEFAULT_MAX_OUTPUT_BYTES: usize = 1_000_000;
pub const DEFAULT_MAX_COMPLETED_JOBS: usize = 1000;
pub const DEFAULT_MAX_CONCURRENT_CLIENTS: usize = 128;
pub const DEFAULT_IDLE_TIMEOUT_SECS: u64 = 300;

pub const DEFAULT_SPEEDYG_TCP_ENABLED: bool = true;
pub const DEFAULT_SPEEDYG_TCP_HOST: &str = "127.0.0.1";
pub const DEFAULT_SPEEDYG_TCP_PORT: u16 = 7878;
pub const DEFAULT_MAX_REJECTED_ATTEMPTS: u32 = 5;
pub const DEFAULT_BLOCK_DURATION_SECS: u64 = 60;

/// Subred o dirección IP individual en formato CIDR (IPv4 o IPv6) para A3-09.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum IpNetwork {
    V4 { network: u32, prefix: u8 },
    V6 { network: u128, prefix: u8 },
}

impl IpNetwork {
    pub fn from_v4(addr: Ipv4Addr, prefix: u8) -> Result<Self, String> {
        if prefix > 32 {
            return Err(format!(
                "Prefijo IPv4 inválido '/{}' (debe ser 0..=32)",
                prefix
            ));
        }
        let mask = if prefix == 0 {
            0
        } else {
            u32::MAX << (32 - prefix)
        };
        Ok(Self::V4 {
            network: u32::from(addr) & mask,
            prefix,
        })
    }

    pub fn from_v6(addr: Ipv6Addr, prefix: u8) -> Result<Self, String> {
        if prefix > 128 {
            return Err(format!(
                "Prefijo IPv6 inválido '/{}' (debe ser 0..=128)",
                prefix
            ));
        }
        let mask = if prefix == 0 {
            0
        } else {
            u128::MAX << (128 - prefix)
        };
        Ok(Self::V6 {
            network: u128::from(addr) & mask,
            prefix,
        })
    }

    /// Devuelve `true` si la dirección IP pertenece a esta subred CIDR.
    pub fn contains(&self, ip: IpAddr) -> bool {
        match (self, ip) {
            (Self::V4 { network, prefix }, IpAddr::V4(v4)) => {
                let mask = if *prefix == 0 {
                    0
                } else {
                    u32::MAX << (32 - *prefix)
                };
                (u32::from(v4) & mask) == *network
            }
            (Self::V6 { network, prefix }, IpAddr::V6(v6)) => {
                let mask = if *prefix == 0 {
                    0
                } else {
                    u128::MAX << (128 - *prefix)
                };
                (u128::from(v6) & mask) == *network
            }
            _ => false,
        }
    }

    /// Devuelve `true` si la subred incluye rangos públicos (no loopback, privada, link-local o VPN CGNAT).
    pub fn includes_public_space(&self) -> bool {
        match *self {
            Self::V4 { network, prefix } => {
                if prefix == 0 {
                    return true;
                }
                let host_mask = if prefix == 32 { 0 } else { u32::MAX >> prefix };
                let first = Ipv4Addr::from(network);
                let last = Ipv4Addr::from(network | host_mask);
                !is_allowed_non_public_v4(first) || !is_allowed_non_public_v4(last)
            }
            Self::V6 { network, prefix } => {
                if prefix == 0 {
                    return true;
                }
                let host_mask = if prefix == 128 {
                    0
                } else {
                    u128::MAX >> prefix
                };
                let first = Ipv6Addr::from(network);
                let last = Ipv6Addr::from(network | host_mask);
                !is_allowed_non_public_v6(first) || !is_allowed_non_public_v6(last)
            }
        }
    }
}

fn is_allowed_non_public_v4(ip: Ipv4Addr) -> bool {
    let oct = ip.octets();
    let is_cgnat_vpn = oct[0] == 100 && (64..=127).contains(&oct[1]);
    ip.is_loopback() || ip.is_private() || ip.is_link_local() || is_cgnat_vpn
}

fn is_allowed_non_public_v6(ip: Ipv6Addr) -> bool {
    ip.is_loopback() || ip.is_unique_local() || ip.is_unicast_link_local()
}

impl FromStr for IpNetwork {
    type Err = String;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        let trimmed = s.trim();
        if let Some((ip_part, prefix_part)) = trimmed.split_once('/') {
            let ip: IpAddr = ip_part
                .parse()
                .map_err(|_| format!("Dirección IP inválida en CIDR '{}'", trimmed))?;
            let prefix: u8 = prefix_part
                .parse()
                .map_err(|_| format!("Prefijo CIDR inválido en '{}'", trimmed))?;
            match ip {
                IpAddr::V4(v4) => Self::from_v4(v4, prefix),
                IpAddr::V6(v6) => Self::from_v6(v6, prefix),
            }
        } else {
            let ip: IpAddr = trimmed
                .parse()
                .map_err(|_| format!("Dirección IP o CIDR inválido '{}'", trimmed))?;
            match ip {
                IpAddr::V4(v4) => Self::from_v4(v4, 32),
                IpAddr::V6(v6) => Self::from_v6(v6, 128),
            }
        }
    }
}

impl fmt::Display for IpNetwork {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match *self {
            Self::V4 { network, prefix } => write!(f, "{}/{}", Ipv4Addr::from(network), prefix),
            Self::V6 { network, prefix } => write!(f, "{}/{}", Ipv6Addr::from(network), prefix),
        }
    }
}

// - struct de configuración en tiempo de ejecución -
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Config {
    pub socket_path: String,
    pub queue_cap: usize,
    pub max_current: usize,
    pub grace_ms: u64,
    pub data_dir: String,
    pub tcp_enabled: bool,
    pub tcp_host: String,
    pub tcp_port: u16,
    pub tcp_allowlist: Vec<IpNetwork>,
    pub max_rejected_attempts: u32,
    pub block_duration_secs: u64,
    pub max_message_bytes: usize,
    pub max_arguments: usize,
    pub max_argument_bytes: usize,
    pub max_output_bytes: usize,
    pub max_completed_jobs: usize,
    // Número máximo de clientes conectados simultaneamente
    pub max_concurrent_clients: usize,
    // Cantidad de segundos inactivos antes de ser desconectado
    pub idle_timeout_secs: u64,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            socket_path: DEFAULT_SPEEDYG_SOCKET.to_string(),
            queue_cap: DEFAULT_QUEUE_CAP,
            max_current: DEFAULT_SPEEDYG_MAX_CURRENT,
            grace_ms: DEFAULT_SPEEDYG_GRACE_MS,
            data_dir: DEFAULT_SPEEDYG_DATA_DIR.to_string(),
            tcp_enabled: DEFAULT_SPEEDYG_TCP_ENABLED,
            tcp_host: DEFAULT_SPEEDYG_TCP_HOST.to_string(),
            tcp_port: DEFAULT_SPEEDYG_TCP_PORT,
            tcp_allowlist: Vec::new(),
            max_rejected_attempts: DEFAULT_MAX_REJECTED_ATTEMPTS,
            block_duration_secs: DEFAULT_BLOCK_DURATION_SECS,
            max_message_bytes: DEFAULT_MAX_MESSAGE_BYTES,
            max_arguments: DEFAULT_MAX_ARGUMENTS,
            max_argument_bytes: DEFAULT_MAX_ARGUMENT_BYTES,
            max_output_bytes: DEFAULT_MAX_OUTPUT_BYTES,
            max_completed_jobs: DEFAULT_MAX_COMPLETED_JOBS,
            max_concurrent_clients: DEFAULT_MAX_CONCURRENT_CLIENTS,
            idle_timeout_secs: DEFAULT_IDLE_TIMEOUT_SECS,
        }
    }
}

impl Config {
    pub fn from_env_and_args() -> Result<Self, String> {
        let args: Vec<String> = env::args().skip(1).collect();
        Self::from_iter_env_and_args(|k| env::var(k), &args)
    }

    pub fn from_iter_env_and_args<F>(get_env: F, args: &[String]) -> Result<Self, String>
    where
        F: Fn(&str) -> Result<String, env::VarError>,
    {
        let mut cfg = Config::default();

        // 1. Variables de entorno
        if let Ok(v) = get_env("SPEEDYG_SOCKET") {
            cfg.socket_path = v;
        }
        if let Ok(v) = get_env("SPEEDYG_QUEUE_CAP") {
            cfg.queue_cap = parse_usize("SPEEDYG_QUEUE_CAP", &v)?;
        }
        if let Ok(v) = get_env("SPEEDYG_MAX_CURRENT") {
            cfg.max_current = parse_usize("SPEEDYG_MAX_CURRENT", &v)?;
        }
        if let Ok(v) = get_env("SPEEDYG_GRACE_MS") {
            cfg.grace_ms = parse_u64("SPEEDYG_GRACE_MS", &v)?; //Política documentada en el ADR de transporte o en la guía técnica
        }
        if let Ok(v) = get_env("SPEEDYG_DATA_DIR") {
            cfg.data_dir = v;
        }
        if let Ok(v) = get_env("SPEEDYG_TCP_ENABLED") {
            cfg.tcp_enabled = parse_bool("SPEEDYG_TCP_ENABLED", &v)?;
        }
        if let Ok(v) = get_env("SPEEDYG_TCP_HOST") {
            cfg.tcp_host = v;
        }
        if let Ok(v) = get_env("SPEEDYG_TCP_PORT") {
            cfg.tcp_port = parse_u16("SPEEDYG_TCP_PORT", &v)?;
        }
        if let Ok(v) = get_env("SPEEDYG_TCP_ALLOWLIST") {
            cfg.tcp_allowlist = parse_network_list("SPEEDYG_TCP_ALLOWLIST", &v)?;
        }
        if let Ok(v) = get_env("SPEEDYG_ALLOWED_NETWORKS") {
            cfg.tcp_allowlist = parse_network_list("SPEEDYG_ALLOWED_NETWORKS", &v)?;
        }
        if let Ok(v) = get_env("SPEEDYG_MAX_REJECTED_ATTEMPTS") {
            cfg.max_rejected_attempts = parse_u32("SPEEDYG_MAX_REJECTED_ATTEMPTS", &v)?;
        }
        if let Ok(v) = get_env("SPEEDYG_BLOCK_DURATION_SECS") {
            cfg.block_duration_secs = parse_u64("SPEEDYG_BLOCK_DURATION_SECS", &v)?;
        }
        if let Ok(v) = get_env("SPEEDYG_MAX_MESSAGE_BYTES") {
            cfg.max_message_bytes = parse_usize("SPEEDYG_MAX_MESSAGE_BYTES", &v)?;
        }
        if let Ok(v) = get_env("SPEEDYG_MAX_ARGUMENTS") {
            cfg.max_arguments = parse_usize("SPEEDYG_MAX_ARGUMENTS", &v)?;
        }
        if let Ok(v) = get_env("SPEEDYG_MAX_ARGUMENT_BYTES") {
            cfg.max_argument_bytes = parse_usize("SPEEDYG_MAX_ARGUMENT_BYTES", &v)?;
        }
        if let Ok(v) = get_env("SPEEDYG_MAX_OUTPUT_BYTES") {
            cfg.max_output_bytes = parse_usize("SPEEDYG_MAX_OUTPUT_BYTES", &v)?;
        }
        if let Ok(v) = get_env("SPEEDYG_MAX_COMPLETED_JOBS") {
            cfg.max_completed_jobs = parse_usize("SPEEDYG_MAX_COMPLETED_JOBS", &v)?;
        }
        if let Ok(v) = get_env("SPEEDYG_MAX_CONCURRENT_CLIENTS") {
            cfg.max_concurrent_clients = parse_usize("SPEEDYG_MAX_CONCURRENT_CLIENTS", &v)?;
        }
        if let Ok(v) = get_env("SPEEDYG_IDLE_TIMEOUT_SECS") {
            cfg.idle_timeout_secs = parse_u64("SPEEDYG_IDLE_TIMEOUT_SECS", &v)?;
        }

        // 2. Flags CLI (mayor precedencia)
        let mut i = 0;
        while i < args.len() {
            match args[i].as_str() {
                "--socket" => {
                    let val = next_arg(args, i, "--socket")?;
                    cfg.socket_path = val.to_string();
                    i += 2;
                }
                "--queue-cap" => {
                    let val = next_arg(args, i, "--queue-cap")?;
                    cfg.queue_cap = parse_usize("--queue-cap", val)?;
                    i += 2;
                }
                "--max-current" => {
                    let val = next_arg(args, i, "--max-current")?;
                    cfg.max_current = parse_usize("--max-current", val)?;
                    i += 2;
                }
                "--grace-ms" => {
                    let val = next_arg(args, i, "--grace-ms")?;
                    cfg.grace_ms = parse_u64("--grace-ms", val)?;
                    i += 2;
                }
                "--data-dir" => {
                    let val = next_arg(args, i, "--data-dir")?;
                    cfg.data_dir = val.to_string();
                    i += 2;
                }
                "--tcp-enabled" => {
                    let val = next_arg(args, i, "--tcp-enabled")?;
                    cfg.tcp_enabled = parse_bool("--tcp-enabled", val)?;
                    i += 2;
                }
                "--disable-tcp" => {
                    cfg.tcp_enabled = false;
                    i += 1;
                }
                "--tcp-host" => {
                    let val = next_arg(args, i, "--tcp-host")?;
                    cfg.tcp_host = val.to_string();
                    i += 2;
                }
                "--tcp-port" => {
                    let val = next_arg(args, i, "--tcp-port")?;
                    cfg.tcp_port = parse_u16("--tcp-port", val)?;
                    i += 2;
                }
                "--tcp-allowlist" => {
                    let val = next_arg(args, i, "--tcp-allowlist")?;
                    cfg.tcp_allowlist = parse_network_list("--tcp-allowlist", val)?;
                    i += 2;
                }
                "--allowed-networks" => {
                    let val = next_arg(args, i, "--allowed-networks")?;
                    cfg.tcp_allowlist = parse_network_list("--allowed-networks", val)?;
                    i += 2;
                }
                "--max-rejected-attempts" => {
                    let val = next_arg(args, i, "--max-rejected-attempts")?;
                    cfg.max_rejected_attempts = parse_u32("--max-rejected-attempts", val)?;
                    i += 2;
                }
                "--block-duration-secs" => {
                    let val = next_arg(args, i, "--block-duration-secs")?;
                    cfg.block_duration_secs = parse_u64("--block-duration-secs", val)?;
                    i += 2;
                }
                "--max-message-bytes" => {
                    let val = next_arg(args, i, "--max-message-bytes")?;
                    cfg.max_message_bytes = parse_usize("--max-message-bytes", val)?;
                    i += 2;
                }
                "--max-arguments" => {
                    let val = next_arg(args, i, "--max-arguments")?;
                    cfg.max_arguments = parse_usize("--max-arguments", val)?;
                    i += 2;
                }
                "--max-argument-bytes" => {
                    let val = next_arg(args, i, "--max-argument-bytes")?;
                    cfg.max_argument_bytes = parse_usize("--max-argument-bytes", val)?;
                    i += 2;
                }
                "--max-concurrent-clients" => {
                    let val = next_arg(args, i, "--max-concurrent-clients")?;
                    cfg.max_concurrent_clients = parse_usize("--max-concurrent-clients", val)?;
                    i += 2;
                }
                "--idle-timeout-secs" => {
                    let val = next_arg(args, i, "--idle-timeout-secs")?;
                    cfg.idle_timeout_secs = parse_u64("--idle-timeout-secs", val)?;
                    i += 2;
                }

                _ => {
                    i += 1;
                }
            }
        }

        cfg.validate()?;
        Ok(cfg)
    }

    pub fn tcp_addr(&self) -> String {
        format!("{}:{}", self.tcp_host, self.tcp_port)
    }

    // Valida los valores finales; retorna un error si alguno es inválido.
    pub fn validate(&self) -> Result<(), String> {
        if self.socket_path.is_empty() {
            return Err("Config: 'socket' no puede estar vacío".to_string());
        }
        if self.queue_cap == 0 {
            return Err("Config: 'queue_cap' no puede ser cero".to_string());
        }
        if self.max_current == 0 {
            return Err("Config: 'max_current' no puede ser cero".to_string());
        }
        if self.grace_ms == 0 {
            return Err("Config: 'grace_ms' no puede ser cero".to_string());
        }
        if self.data_dir.is_empty() {
            return Err("Config: 'data_dir' no puede estar vacío".to_string());
        }

        // A3-09: ninguna entrada en allowed_networks / tcp_allowlist puede autorizar rangos públicos
        for net in &self.tcp_allowlist {
            if net.includes_public_space() {
                return Err(format!(
                    "Config: la red '{}' en allow-list incluye direcciones públicas no permitidas (A3-09 / RNF-13)",
                    net
                ));
            }
        }

        if self.max_rejected_attempts == 0 {
            return Err("Config: 'max_rejected_attempts' no puede ser cero".to_string());
        }
        if self.block_duration_secs == 0 {
            return Err("Config: 'block_duration_secs' no puede ser cero".to_string());
        }

        if self.tcp_enabled {
            if self.tcp_port == 0 {
                return Err("Config: 'tcp_port' no puede ser cero".to_string());
            }
            let ip: IpAddr = self.tcp_host.parse().map_err(|_| {
                format!(
                    "Config: 'tcp_host' debe ser una dirección IP válida, se recibió '{}'",
                    self.tcp_host
                )
            })?;
            // RNF-12 / A3-09: prohibido escuchar en 0.0.0.0 o IPs no-loopback sin allow-list
            if !ip.is_loopback() && self.tcp_allowlist.is_empty() {
                return Err(format!(
                    "Config: 'tcp_host' ({}) no es loopback y requiere una allow-list configurada (A3-09)",
                    ip
                ));
            }
        }

        if self.max_message_bytes == 0 {
            return Err("Config: 'max_message_bytes' no puede ser cero".to_string());
        }
        if self.max_arguments == 0 {
            return Err("Config: 'max_arguments' no puede ser cero".to_string());
        }
        if self.max_argument_bytes == 0 {
            return Err("Config: 'max_argument_bytes' no puede ser cero".to_string());
        }
        if self.max_output_bytes == 0 {
            return Err("Config: 'max_output_bytes' no puede ser cero".to_string());
        }
        if self.max_completed_jobs == 0 {
            return Err("Config: 'max_completed_jobs' no puede ser cero".to_string());
        }

        if self.max_concurrent_clients == 0 {
            return Err("Config: 'max_concurrent_clients' no puede ser cero".to_string());
        }
        if self.idle_timeout_secs < 2 {
            return Err("Config: 'idle_timeout_secs' no puede ser menor a 2 segundos".to_string());
        }
        Ok(())
    }
}

// Helpers de parseo
fn next_arg<'a>(args: &'a [String], i: usize, flag: &str) -> Result<&'a str, String> {
    args.get(i + 1)
        .map(|s| s.as_str())
        .ok_or_else(|| format!("Flag {} requiere un argumento", flag))
}

fn parse_usize(flag: &str, val: &str) -> Result<usize, String> {
    val.parse::<usize>().map_err(|_| {
        format!(
            "Config: '{}' requiere un número entero válido, se recibió '{}'",
            flag, val
        )
    })
}

fn parse_u32(flag: &str, val: &str) -> Result<u32, String> {
    val.parse::<u32>().map_err(|_| {
        format!(
            "Config: '{}' requiere un número entero válido, se recibió '{}'",
            flag, val
        )
    })
}

fn parse_u64(flag: &str, val: &str) -> Result<u64, String> {
    val.parse::<u64>().map_err(|_| {
        format!(
            "Config: '{}' requiere un número entero válido, se recibió '{}'",
            flag, val
        )
    })
}

fn parse_u16(flag: &str, val: &str) -> Result<u16, String> {
    val.parse::<u16>().map_err(|_| {
        format!(
            "Config: '{}' requiere un puerto válido (1-65535), se recibió '{}'",
            flag, val
        )
    })
}

fn parse_bool(flag: &str, val: &str) -> Result<bool, String> {
    match val.trim().to_ascii_lowercase().as_str() {
        "1" | "true" | "yes" | "on" => Ok(true),
        "0" | "false" | "no" | "off" => Ok(false),
        _ => Err(format!(
            "Config: '{}' requiere un booleano válido (true/false/1/0), se recibió '{}'",
            flag, val
        )),
    }
}

fn parse_network_list(flag: &str, val: &str) -> Result<Vec<IpNetwork>, String> {
    if val.trim().is_empty() {
        return Ok(Vec::new());
    }
    val.split(',')
        .map(|raw| {
            let trimmed = raw.trim();
            if trimmed.is_empty() {
                return Err(format!(
                    "Config: '{}' contiene una entrada vacía en la lista de redes",
                    flag
                ));
            }
            trimmed
                .parse::<IpNetwork>()
                .map_err(|e| format!("Config: '{}': {}", flag, e))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn empty_env(_: &str) -> Result<String, env::VarError> {
        Err(env::VarError::NotPresent)
    }

    #[test]
    fn defaults_bind_loopback_tcp() {
        let cfg = Config::from_iter_env_and_args(empty_env, &[]).unwrap();
        assert!(cfg.tcp_enabled);
        assert_eq!(cfg.tcp_host, "127.0.0.1");
        assert_eq!(cfg.tcp_port, 7878);
        assert!(cfg.tcp_allowlist.is_empty());
        assert_eq!(cfg.max_rejected_attempts, DEFAULT_MAX_REJECTED_ATTEMPTS);
        assert_eq!(cfg.block_duration_secs, DEFAULT_BLOCK_DURATION_SECS);
    }

    #[test]
    fn rejects_unspecified_or_public_ip_without_allowlist() {
        let args_zero = vec!["--tcp-host".to_string(), "0.0.0.0".to_string()];
        let err_zero = Config::from_iter_env_and_args(empty_env, &args_zero).unwrap_err();
        assert!(err_zero.contains("allow-list"));

        let args_pub = vec!["--tcp-host".to_string(), "198.51.100.25".to_string()];
        let err_pub = Config::from_iter_env_and_args(empty_env, &args_pub).unwrap_err();
        assert!(err_pub.contains("allow-list"));
    }

    #[test]
    fn allows_non_loopback_with_cidr_allowlist() {
        let args = vec![
            "--tcp-host".to_string(),
            "0.0.0.0".to_string(),
            "--allowed-networks".to_string(),
            "127.0.0.1/32, 192.168.0.0/16, 100.64.0.0/10".to_string(),
        ];
        let cfg = Config::from_iter_env_and_args(empty_env, &args).unwrap();
        assert_eq!(cfg.tcp_host, "0.0.0.0");
        assert_eq!(cfg.tcp_allowlist.len(), 3);
    }

    #[test]
    fn rejects_public_cidr_in_allowlist() {
        let args_pub_ip = vec!["--tcp-allowlist".to_string(), "8.8.8.8/32".to_string()];
        let err = Config::from_iter_env_and_args(empty_env, &args_pub_ip).unwrap_err();
        assert!(err.contains("públicas"));

        let args_broad = vec![
            "--allowed-networks".to_string(),
            "192.168.0.0/8".to_string(),
        ];
        let err_broad = Config::from_iter_env_and_args(empty_env, &args_broad).unwrap_err();
        assert!(err_broad.contains("públicas"));
    }

    #[test]
    fn cidr_membership_ipv4_and_ipv6() {
        let lan_v4: IpNetwork = "192.168.1.0/24".parse().unwrap();
        assert!(lan_v4.contains("192.168.1.1".parse().unwrap()));
        assert!(lan_v4.contains("192.168.1.254".parse().unwrap()));
        assert!(!lan_v4.contains("192.168.2.1".parse().unwrap()));
        assert!(!lan_v4.contains("::1".parse().unwrap()));

        let single_v4: IpNetwork = "10.0.0.5".parse().unwrap();
        assert!(single_v4.contains("10.0.0.5".parse().unwrap()));
        assert!(!single_v4.contains("10.0.0.6".parse().unwrap()));

        let ula_v6: IpNetwork = "fd00::/8".parse().unwrap();
        assert!(ula_v6.contains("fd12:3456:789a::1".parse().unwrap()));
        assert!(!ula_v6.contains("2001:db8::1".parse().unwrap()));

        let lo_v6: IpNetwork = "::1/128".parse().unwrap();
        assert!(lo_v6.contains("::1".parse().unwrap()));
        assert!(!lo_v6.contains("::2".parse().unwrap()));
    }

    #[test]
    fn cli_overrides_env_and_supports_disable_tcp() {
        let env_fn = |k: &str| match k {
            "SPEEDYG_TCP_HOST" => Ok("127.0.0.1".to_string()),
            "SPEEDYG_TCP_PORT" => Ok("8080".to_string()),
            _ => Err(env::VarError::NotPresent),
        };
        let args = vec![
            "--tcp-port".to_string(),
            "9090".to_string(),
            "--disable-tcp".to_string(),
        ];
        let cfg = Config::from_iter_env_and_args(env_fn, &args).unwrap();
        assert!(!cfg.tcp_enabled);
        assert_eq!(cfg.tcp_port, 9090);
    }

    #[test]
    fn rejects_invalid_port_or_ip() {
        let bad_port = vec!["--tcp-port".to_string(), "0".to_string()];
        assert!(Config::from_iter_env_and_args(empty_env, &bad_port).is_err());

        let bad_ip = vec!["--tcp-host".to_string(), "not-an-ip".to_string()];
        assert!(Config::from_iter_env_and_args(empty_env, &bad_ip).is_err());
    }
}
