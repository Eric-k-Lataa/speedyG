// src/bin/speedyg.rs

// Cliente CLI del demonio speedyG.
// El socket al que se conecta se determina en este orden:
//      1. Flag --socket <ruta>
//      2. Variable de entorno SPEEDYG_SOCKET
//      3. Valor por defecto: /tmp/speedyg.sock

use speedyG::protocol::attach_version_header;
use std::env;
use std::process;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::UnixStream;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let raw_args: Vec<String> = env::args().skip(1).collect();

    let mut socket_path =
        env::var("SPEEDYG_SOCKET").unwrap_or_else(|_| "/tmp/speedyg.sock".to_string());
    let mut command_args: Vec<String> = Vec::new();

    let mut i = 0;
    while i < raw_args.len() {
        if raw_args[i] == "--socket" {
            if let Some(val) = raw_args.get(i + 1) {
                socket_path = val.clone();
                i += 2;
            } else {
                eprintln!("Error: Falta el valor para la opción --socket");
                process::exit(2);
            }
        } else {
            command_args.push(raw_args[i].clone());
            i += 1;
        }
    }

    if command_args.is_empty() {
        eprintln!("Uso: speedyg [--socket <path>] <comando> [args...]");
        process::exit(2);
    }

    let command_raw = command_args.join(" ");
    let wire_message = format!("{}\n", attach_version_header(&command_raw));

    let mut stream = match UnixStream::connect(&socket_path).await {
        Ok(stream) => stream,
        Err(e) => {
            eprintln!(
                "Error: No se pudo conectar al demonio speedyg (socket: {}): {}",
                socket_path, e
            );
            process::exit(1);
        }
    };

    if let Err(e) = stream.write_all(wire_message.as_bytes()).await {
        eprintln!("Error al enviar datos al demonio: {}", e);
        process::exit(1);
    }
    let _ = stream.shutdown().await;

    if let Err(e) = stream.flush().await {
        eprintln!("Error al vaciar el buffer de envío: {}", e);
        process::exit(1);
    }

    let mut response = String::new();
    if let Err(e) = stream.read_to_string(&mut response).await {
        eprintln!("Error al leer la respuesta del demonio: {}", e);
        process::exit(1);
    }

    if response.starts_with("Error") {
        eprint!("{}", response);
        process::exit(1);
    }

    print!("{}", response);

    Ok(())
}
