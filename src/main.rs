use speedyG::config::{Config, IpNetwork};
use speedyG::executor::Executor;
use speedyG::logger::EventLogger;
use speedyG::parser::parse_with_limits;
use speedyG::persistence::{cargar_scheduler, guardar_scheduler};
use speedyG::protocol::parse_and_validate_header;
use speedyG::scheduler::{CancelOutcome, Scheduler};
use speedyG::state_machine::JobState;
use std::collections::HashMap;
use std::fs;
use std::net::{IpAddr, SocketAddr};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};
use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncWrite, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, UnixListener};
use tokio::signal::unix::{signal, SignalKind};
use tokio::sync::Semaphore;
use tokio::time::timeout;
use tracing::{error, info, warn};

type SharedScheduler = Arc<Mutex<Scheduler>>;

fn lock(s: &SharedScheduler) -> MutexGuard<'_, Scheduler> {
    s.lock().unwrap_or_else(|e| {
        warn!("Mutex del Scheduler envenenado; se recupera el estado");
        e.into_inner()
    })
}

fn persistir(sched: &Scheduler) {
    if let Err(e) = guardar_scheduler(sched) {
        error!("Error al guardar scheduler: {}", e);
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum AccessDecision {
    Allowed,
    Rejected {
        attempts: u32,
        newly_blocked: bool,
        block_duration_secs: u64,
    },
    TemporarilyBlocked {
        remaining_secs: u64,
    },
}

#[derive(Debug, Clone)]
struct IpAttemptState {
    rejected_count: u32,
    blocked_until: Option<Instant>,
}

struct TcpAccessGuard {
    allowlist: Vec<IpNetwork>,
    max_rejected_attempts: u32,
    block_duration: Duration,
    attempts: HashMap<IpAddr, IpAttemptState>,
}

impl TcpAccessGuard {
    fn new(
        allowlist: Vec<IpNetwork>,
        max_rejected_attempts: u32,
        block_duration_secs: u64,
    ) -> Self {
        Self {
            allowlist,
            max_rejected_attempts,
            block_duration: Duration::from_secs(block_duration_secs),
            attempts: HashMap::new(),
        }
    }

    fn is_ip_authorized(&self, ip: IpAddr) -> bool {
        // A3-09: sin allow-list configurada, únicamente se acepta localhost
        if self.allowlist.is_empty() {
            return ip.is_loopback();
        }
        self.allowlist.iter().any(|net| net.contains(ip))
    }

    fn evaluate(&mut self, peer: &SocketAddr, now: Instant) -> AccessDecision {
        let ip = peer.ip();

        if let Some(state) = self.attempts.get_mut(&ip) {
            if let Some(until) = state.blocked_until {
                if now < until {
                    let remaining_secs = until.saturating_duration_since(now).as_secs().max(1);
                    return AccessDecision::TemporarilyBlocked { remaining_secs };
                }
                state.blocked_until = None;
                state.rejected_count = 0;
            }
        }

        if self.is_ip_authorized(ip) {
            return AccessDecision::Allowed;
        }

        let state = self.attempts.entry(ip).or_insert(IpAttemptState {
            rejected_count: 0,
            blocked_until: None,
        });
        state.rejected_count += 1;

        let newly_blocked = state.rejected_count >= self.max_rejected_attempts;
        if newly_blocked {
            state.blocked_until = Some(now + self.block_duration);
        }

        AccessDecision::Rejected {
            attempts: state.rejected_count,
            newly_blocked,
            block_duration_secs: self.block_duration.as_secs(),
        }
    }
}

async fn read_message_line<R>(
    reader: &mut BufReader<R>,
    max_message_bytes: usize,
) -> Result<Option<String>, String>
where
    R: AsyncRead + Unpin,
{
    let mut raw = Vec::new();
    let mut chunk = Vec::new();
    loop {
        chunk.clear();
        let n = reader
            .read_until(b'\n', &mut chunk)
            .await
            .map_err(|e| format!("Error de lectura en el socket: {}", e))?;
        if n == 0 {
            if raw.is_empty() {
                return Ok(None);
            } else {
                warn!("Cliente desconectado con mensaje incompleto (sin salto de línea); solicitud descartada sin efecto");
                return Ok(None);
            }
        }
        if raw.len() + chunk.len() > max_message_bytes {
            return Err("Error: el mensaje supera el tamanio maximo permitido.\n".to_string());
        }
        raw.extend_from_slice(&chunk);
        if raw.ends_with(b"\n") {
            break;
        }
    }
    let text = String::from_utf8(raw).map_err(|_| {
        "Error: mensaje rechazado por formato UTF-8 invalido. Envia texto valido.\n".to_string()
    })?;
    Ok(Some(text))
}

#[allow(clippy::too_many_arguments)]
async fn handle_client<S>(
    stream: S,
    client_ip: String,
    scheduler: SharedScheduler,
    event_logger: EventLogger,
    service_started_at: Instant,
    grace_ms: u64,
    max_current: usize,
    max_output_bytes: usize,
    max_completed_jobs: usize,
    max_message_bytes: usize,
    max_arguments: usize,
    max_argument_bytes: usize,
    idle_timeout_secs: u64,
    _permit: tokio::sync::OwnedSemaphorePermit,
) where
    S: AsyncRead + AsyncWrite + Unpin,
{
    let mut reader = BufReader::new(stream);
    let idle_duration = Duration::from_secs(idle_timeout_secs);

    loop {
        let read_res = timeout(
            idle_duration,
            read_message_line(&mut reader, max_message_bytes),
        )
        .await;

        let raw_msg = match read_res {
            Ok(Ok(Some(msg))) => msg,
            Ok(Ok(None)) => {
                event_logger.info_with_origin(
                    "client_disconnected",
                    None,
                    Some(&client_ip),
                    None,
                    "Cliente desconectado (fin de flujo)",
                );
                return;
            }
            Ok(Err(err_msg)) => {
                warn!("Solicitud rechazada: {}", err_msg.trim());
                event_logger.warn_with_origin(
                    "request_rejected",
                    None,
                    Some(&client_ip),
                    None,
                    err_msg.trim(),
                );
                let _ = reader.get_mut().write_all(err_msg.as_bytes()).await;
                let _ = reader.get_mut().shutdown().await;
                event_logger.info_with_origin(
                    "client_disconnected",
                    None,
                    Some(&client_ip),
                    None,
                    "Cliente desconectado tras solicitud rechazada",
                );
                return;
            }
            Err(_) => {
                warn!(
                    "Conexión cerrada por inactividad tras {}s",
                    idle_timeout_secs
                );
                event_logger.warn_with_origin(
                    "client_disconnected",
                    None,
                    Some(&client_ip),
                    None,
                    &format!(
                        "Conexión cerrada por inactividad tras {}s",
                        idle_timeout_secs
                    ),
                );
                let msg = "Error: conexión cerrada por inactividad.\n";
                let _ = reader.get_mut().write_all(msg.as_bytes()).await;
                let _ = reader.get_mut().shutdown().await;
                return;
            }
        };

        let req_id = event_logger.next_request_id();
        event_logger.info_with_origin(
            "request_received",
            Some(&req_id),
            Some(&client_ip),
            None,
            "Solicitud recibida",
        );

        let without_newline = raw_msg
            .strip_suffix("\r\n")
            .or_else(|| raw_msg.strip_suffix('\n'))
            .unwrap_or(&raw_msg);
        let input_str = without_newline.trim();

        if input_str.is_empty() {
            warn!("Solicitud rechazada: mensaje vacio");
            event_logger.warn_with_origin(
                "request_rejected",
                Some(&req_id),
                Some(&client_ip),
                None,
                "Solicitud rechazada: mensaje vacio",
            );
            let msg = "Error: mensaje vacio. Envia un comando valido.\n";
            if let Err(e) = reader.get_mut().write_all(msg.as_bytes()).await {
                error!("Error al escribir en el socket: {}", e);
                return;
            }
            continue;
        }

        if input_str.chars().any(|c| c.is_control()) {
            warn!("Solicitud rechazada: contiene caracteres de control");
            event_logger.warn_with_origin(
                "request_rejected",
                Some(&req_id),
                Some(&client_ip),
                None,
                "Solicitud rechazada: contiene caracteres de control",
            );
            let msg = "Error: el mensaje contiene caracteres no permitidos.\n";
            if let Err(e) = reader.get_mut().write_all(msg.as_bytes()).await {
                error!("Error al escribir en el socket: {}", e);
                return;
            }
            continue;
        }

        let payload = match parse_and_validate_header(input_str) {
            Ok(cmd_line) => cmd_line,
            Err(err_msg) => {
                warn!("Solicitud rechazada por protocolo: {}", err_msg);
                event_logger.warn_with_origin(
                    "request_rejected",
                    Some(&req_id),
                    Some(&client_ip),
                    None,
                    &format!("Solicitud rechazada por protocolo: {}", err_msg),
                );
                let out = format!("Error de protocolo: {}\n", err_msg);
                if let Err(e) = reader.get_mut().write_all(out.as_bytes()).await {
                    error!("Error al escribir en el socket: {}", e);
                    return;
                }
                continue;
            }
        };

        if payload.trim().is_empty() {
            let msg = "Error: mensaje vacio. Envia un comando valido.\n";
            if let Err(e) = reader.get_mut().write_all(msg.as_bytes()).await {
                error!("Error al escribir en el socket: {}", e);
                return;
            }
            continue;
        }

        if payload.chars().any(|c| c.is_control()) {
            let msg = "Error: el mensaje contiene caracteres no permitidos.\n";
            if let Err(e) = reader.get_mut().write_all(msg.as_bytes()).await {
                error!("Error al escribir en el socket: {}", e);
                return;
            }
            continue;
        }

        let response = match parse_with_limits(payload.trim(), max_arguments, max_argument_bytes) {
            Ok(cmd) => match cmd.program.as_str() {
                "health" => {
                    let uptime_seconds = service_started_at.elapsed().as_secs();

                    // Consultar los últimos 3 errores de la bitácora.
                    let (recent_errors, errors_status) =
                        match fs::read_to_string(event_logger.path()) {
                            Ok(content) => {
                                let errors: Vec<serde_json::Value> = content
                                    .lines()
                                    .rev()
                                    .filter_map(|line| serde_json::from_str(line).ok())
                                    .filter(|record: &serde_json::Value| {
                                        record.get("level").and_then(|v| v.as_str()) == Some("WARN")
                                    })
                                    .take(3)
                                    .collect();

                                (
                                    serde_json::to_string(&errors)
                                        .unwrap_or_else(|_| "[]".to_string()),
                                    "available".to_string(),
                                )
                            }
                            Err(e) => ("[]".to_string(), format!("unavailable: {}", e)),
                        };

                    let sched = lock(&scheduler);
                    let running = sched.filter_jobs_by_state("running").len();
                    let queued = sched.filter_jobs_by_state("queued").len();
                    format!(
                        "status=active\n\
                         service_version={}\n\
                         uptime_seconds={}\n\
                         running={}\n\
                         queued={}\n\
                         queue_capacity={}\n\
			 recent_errors={}\n\
         		 recent_errors_status={}\n",
                        env!("CARGO_PKG_VERSION"),
                        uptime_seconds,
                        running,
                        queued,
                        sched.get_queue_cap(),
                        recent_errors,
                        errors_status
                    )
                }
                "help" => "Comandos disponibles: health, help, status [id], cancel <id>, list\n"
                    .to_string(),
                "status" => {
                    let sched = lock(&scheduler);
                    if let Some(id_str) = cmd.args.first() {
                        let arg = id_str;
                        if let Ok(id) = arg.parse::<u32>() {
                            match sched.get_job(id) {
                                Some(job) => format!("{}\n", job),
                                None => format!("Error: Job #{} no encontrado\n", id),
                            }
                        } else {
                            let filtrados = sched.filter_jobs_by_state(arg);
                            if filtrados.is_empty() {
                                format!("No hay jobs con el estado '{}'.\n", arg)
                            } else {
                                let mut out = format!("--- Jobs con estado '{}' ---\n", arg);
                                for job in filtrados {
                                    out.push_str(&format!("{}\n", job.summary_string()));
                                }
                                out
                            }
                        }
                    } else {
                        let pending = sched.pending_jobs();
                        let history = sched.history_jobs();
                        if pending.is_empty() && history.is_empty() {
                            "No hay jobs registrados.\n".to_string()
                        } else {
                            let mut out = String::new();
                            if !pending.is_empty() {
                                out.push_str("--- Pendientes / En ejecución ---\n");
                                for job in pending {
                                    out.push_str(&format!("{}\n", job.summary_string()));
                                }
                            }
                            if !history.is_empty() {
                                out.push_str("--- Historial ---\n");
                                for job in history {
                                    out.push_str(&format!("{}\n", job.summary_string()));
                                }
                            }
                            out
                        }
                    }
                }
                "output" => {
                    let sched = lock(&scheduler);
                    match cmd.args.first().and_then(|s| s.parse::<u32>().ok()) {
                        Some(id) => match sched.get_job(id) {
                            Some(job) => {
                                match job.format_output(cmd.args.get(1).map(|s| s.as_str())) {
                                    Ok(text) => text,
                                    Err(err_msg) => err_msg,
                                }
                            }
                            None => format!("Error: Job #{} no encontrado\n", id),
                        },
                        None => "Error: ID de trabajo inválido\n".to_string(),
                    }
                }
                "cancel" => {
                    if let Some(id_str) = cmd.args.first() {
                        match id_str.parse::<u32>() {
                            Ok(id) => {
                                let (outcome, pid_opt, job_req_id, respuesta) = {
                                    let mut sched = lock(&scheduler);
                                    let orig_req = sched.get_job_request_id(id);
                                    let (outcome, pid) = sched.try_cancel(id);
                                    if outcome == CancelOutcome::Canceled {
                                        persistir(&sched);
                                    }
                                    (outcome, pid, orig_req, mensaje_cancelacion(id, outcome))
                                };

                                match outcome {
                                    CancelOutcome::Canceled => {
                                        event_logger.info(
                                            "job_canceled",
                                            Some(&req_id),
                                            Some(id),
                                            &format!("Cancelación solicitada para trabajo #{}", id),
                                        );
                                        if let Some(pid) = pid_opt {
                                            let logger_kill = event_logger.clone();
                                            let orig_req_kill = job_req_id.clone();
                                            tokio::spawn(async move {
                                                let escalated =
                                                    Executor::kill_process_group(pid, grace_ms)
                                                        .await;
                                                if escalated {
                                                    logger_kill.warn(
                                                        "job_escalation_sigkill",
                                                        orig_req_kill.as_deref(),
                                                        Some(id),
                                                        &format!(
                                                            "Trabajo #{} escalado a SIGKILL tras vencer grace_ms",
                                                            id
                                                        ),
                                                    );
                                                }
                                            });
                                        }
                                        info!("Job #{} cancelado", id);
                                        despachar(
                                            Arc::clone(&scheduler),
                                            event_logger.clone(),
                                            max_current,
                                            max_output_bytes,
                                            max_completed_jobs,
                                        );
                                    }
                                    CancelOutcome::AlreadyCanceled => {
                                        warn!(
                                            "Cancelación rechazada: Job #{} ya estaba cancelado",
                                            id
                                        );
                                        event_logger.warn(
                                            "request_rejected",
                                            Some(&req_id),
                                            Some(id),
                                            &format!(
                                                "Cancelación rechazada para trabajo #{}: ya estaba cancelado (AlreadyCanceled)",
                                                id
                                            ),
                                        );
                                    }
                                    CancelOutcome::AlreadyFinished(estado) => {
                                        warn!(
                                            "Cancelación rechazada: Job #{} ya terminó ({:?})",
                                            id, estado
                                        );
                                        event_logger.warn(
                                            "request_rejected",
                                            Some(&req_id),
                                            Some(id),
                                            &format!(
                                                "Cancelación rechazada para trabajo #{}: ya terminó en estado {:?} (AlreadyFinished)",
                                                id, estado
                                            ),
                                        );
                                    }
                                    CancelOutcome::NotFound => {
                                        warn!("Cancelación rechazada: Job #{} no encontrado", id);
                                        event_logger.warn(
                                            "request_rejected",
                                            Some(&req_id),
                                            Some(id),
                                            &format!(
                                                "Cancelación rechazada para trabajo #{}: no encontrado (NotFound)",
                                                id
                                            ),
                                        );
                                    }
                                }

                                respuesta
                            }
                            Err(_) => {
                                event_logger.warn(
                                    "request_rejected",
                                    Some(&req_id),
                                    None,
                                    "Cancelación rechazada: ID inválido (no es entero positivo)",
                                );
                                "Error: El ID debe ser un número entero positivo\n".to_string()
                            }
                        }
                    } else {
                        event_logger.warn(
                            "request_rejected",
                            Some(&req_id),
                            None,
                            "Cancelación rechazada: falta argumento <id>",
                        );
                        "Uso: cancel <id>\n".to_string()
                    }
                }
                _ => {
                    let resultado = {
                        let mut sched = lock(&scheduler);
                        match sched.add_job(cmd.program.clone(), cmd.args.clone()) {
                            Ok(job) => {
                                let job_id = job.get_id();
                                let full_command = job.get_command_line();
                                sched.set_job_request_id(job_id, req_id.clone());
                                persistir(&sched);
                                Ok((job_id, full_command))
                            }
                            Err(error) => Err(error),
                        }
                    };
                    match resultado {
                        Ok((job_id, _full_command)) => {
                            event_logger.info(
                                "job_queued",
                                Some(&req_id),
                                Some(job_id),
                                &format!(
                                    "Trabajo #{} encolado (programa: {})",
                                    job_id, cmd.program
                                ),
                            );
                            despachar(
                                Arc::clone(&scheduler),
                                event_logger.clone(),
                                max_current,
                                max_output_bytes,
                                max_completed_jobs,
                            );
                            format!("Job #{} encolado correctamente\n", job_id)
                        }
                        Err(error) => {
                            event_logger.warn(
                                "job_rejected",
                                Some(&req_id),
                                None,
                                "Trabajo rechazado: cola en capacidad máxima",
                            );
                            format!("{}\n", error)
                        }
                    }
                }
            },
            Err(err_msg) => {
                warn!("Solicitud rechazada: {}", err_msg);
                event_logger.warn(
                    "request_rejected",
                    Some(&req_id),
                    None,
                    &format!("Error de sintaxis: {}", err_msg),
                );
                format!("Error de sintaxis: {}\n", err_msg)
            }
        };

        if let Err(e) = reader.get_mut().write_all(response.as_bytes()).await {
            warn!(
                "Cliente desconectado o error al enviar respuesta ({}); el estado ya aplicado en el scheduler se conserva",
                e
            );
            return;
        }
    }
}

#[allow(clippy::too_many_arguments)]
async fn try_spawn_client<S>(
    stream: S,
    peer_label: String,
    semaphore: &Arc<Semaphore>,
    max_concurrent_clients: usize,
    scheduler: SharedScheduler,
    event_logger: EventLogger,
    service_started_at: Instant,
    grace_ms: u64,
    max_current: usize,
    max_output_bytes: usize,
    max_completed_jobs: usize,
    max_message_bytes: usize,
    max_arguments: usize,
    max_argument_bytes: usize,
    idle_timeout_secs: u64,
) where
    S: AsyncRead + AsyncWrite + Unpin + Send + 'static,
{
    let permit = match semaphore.clone().try_acquire_owned() {
        Ok(permit) => permit,
        Err(_) => {
            warn!(
                "Conexión rechazada ({}): límite de {} clientes simultáneos alcanzado",
                peer_label, max_concurrent_clients
            );
            let mut reader = BufReader::new(stream);
            let mut discard = Vec::new();
            let _ = timeout(
                Duration::from_millis(100),
                reader.read_until(b'\n', &mut discard),
            )
            .await;

            let msg = "Error: servidor saturado, límite de clientes simultáneos alcanzado.\n";
            let _ = reader.get_mut().write_all(msg.as_bytes()).await;
            let _ = reader.get_mut().flush().await;
            let _ = reader.get_mut().shutdown().await;
            return;
        }
    };

    tokio::spawn(handle_client(
        stream,
        peer_label,
        scheduler,
        event_logger,
        service_started_at,
        grace_ms,
        max_current,
        max_output_bytes,
        max_completed_jobs,
        max_message_bytes,
        max_arguments,
        max_argument_bytes,
        idle_timeout_secs,
        permit,
    ));
}

#[allow(clippy::too_many_arguments)]
fn lanzar_job(
    scheduler: SharedScheduler,
    event_logger: EventLogger,
    job_id: u32,
    job_request_id: Option<String>,
    job_client_ip: Option<String>,
    full_command: String,
    max_current: usize,
    max_output_bytes: usize,
    max_completed_jobs: usize,
) {
    tokio::spawn(async move {
        let orig_req = job_request_id.as_deref();
        let orig_ip = job_client_ip.as_deref();

        // Verificar que el Job siga en estado Running antes de ejecutarlo
        {
            let sched = lock(&scheduler);
            if !matches!(
                sched.get_job(job_id).map(|job| job.get_state()),
                Some(JobState::Running)
            ) {
                warn!(
                    "Job #{} ya no está en ejecución (¿cancelado?); no se ejecuta",
                    job_id
                );
                event_logger.info_with_origin(
                    "job_canceled_completed",
                    orig_req,
                    orig_ip,
                    Some(job_id),
                    &format!(
                        "Ciclo cerrado: trabajo #{} cancelado antes de iniciar ejecución",
                        job_id
                    ),
                );
                return;
            }
        }

        // Ejecutar y obtener pid
        info!("Job #{} ejecutando: {}", job_id, full_command);
        event_logger.info_with_origin(
            "job_started",
            orig_req,
            orig_ip,
            Some(job_id),
            &format!("Iniciando ejecución de trabajo #{}", job_id),
        );

        // 1. Lanzamos el proceso inmediatamente para obtener el PID
        let (child, pid_opt) = match Executor::spawn_cmd(&full_command) {
            Ok(res) => res,
            Err(e) => {
                event_logger.error_with_origin(
                    "job_error",
                    orig_req,
                    orig_ip,
                    Some(job_id),
                    &format!("Error al iniciar proceso del trabajo #{}: {}", job_id, e),
                );
                let mut sched = lock(&scheduler);
                sched.complete_job(job_id, 1, "".into(), e, false, max_completed_jobs);
                return;
            }
        };

        // Verificamos que sigue el job activo en la cola y registramos PID
        let sigue_activo = {
            let mut sched = lock(&scheduler);
            if let Some(pid) = pid_opt {
                sched.set_job_pid(job_id, pid)
            } else {
                sched
                    .pending_jobs()
                    .iter()
                    .any(|j| j.get_id() == job_id && matches!(j.get_state(), JobState::Running))
            }
        };

        if !sigue_activo {
            warn!(
                "Job #{} cancelado durante spawn; terminando proceso",
                job_id
            );
            if let Some(pid) = pid_opt {
                let escalated = Executor::kill_process_group(pid, 100).await;
                if escalated {
                    event_logger.warn_with_origin(
                        "job_escalation_sigkill",
                        orig_req,
                        orig_ip,
                        Some(job_id),
                        &format!(
                            "Trabajo #{} escalado a SIGKILL durante cancelación en spawn",
                            job_id
                        ),
                    );
                }
            }
            let _ = Executor::wait_child(child, max_output_bytes).await;
            event_logger.info_with_origin(
                "job_canceled_completed",
                orig_req,
                orig_ip,
                Some(job_id),
                &format!(
                    "Ciclo cerrado: trabajo #{} terminado tras cancelación durante spawn",
                    job_id
                ),
            );
            return;
        }

        // Esperamos a que el proceso termine de forma asíncrona
        let exec_result = Executor::wait_child(child, max_output_bytes).await;

        if exec_result.output_truncated {
            event_logger.warn_with_origin(
                "job_output_truncated",
                orig_req,
                orig_ip,
                Some(job_id),
                &format!(
                    "Salida del trabajo #{} truncada al alcanzar el límite máximo",
                    job_id
                ),
            );
        }

        // Marcar como completado y guardar.
        {
            let mut sched = lock(&scheduler);
            let ya_cancelado = sched
                .history_jobs()
                .iter()
                .any(|j| j.get_id() == job_id && matches!(j.get_state(), JobState::Canceled));
            if ya_cancelado {
                info!(
                    "Job #{} ya estaba cancelado; cerrando ciclo tras wait_child",
                    job_id
                );
                event_logger.info_with_origin(
                    "job_canceled_completed",
                    orig_req,
                    orig_ip,
                    Some(job_id),
                    &format!(
                        "Ciclo cerrado: trabajo #{} finalizado tras cancelación (exit_code={})",
                        job_id, exec_result.exit_code
                    ),
                );
            } else if sched.complete_job(
                job_id,
                exec_result.exit_code,
                exec_result.stdout,
                exec_result.stderr,
                exec_result.output_truncated,
                max_completed_jobs,
            ) {
                persistir(&sched);
                info!(
                    "Job #{} terminó con código {}",
                    job_id, exec_result.exit_code
                );
                if exec_result.exit_code == 0 {
                    event_logger.info_with_origin(
                        "job_finished",
                        orig_req,
                        orig_ip,
                        Some(job_id),
                        &format!(
                            "Trabajo #{} finalizado con exit_code={}",
                            job_id, exec_result.exit_code
                        ),
                    );
                } else if exec_result.exit_code > 128 {
                    event_logger.error_with_origin(
                        "job_error",
                        orig_req,
                        orig_ip,
                        Some(job_id),
                        &format!(
                            "Trabajo #{} terminado por señal (exit_code={})",
                            job_id, exec_result.exit_code
                        ),
                    );
                } else {
                    event_logger.warn_with_origin(
                        "job_error",
                        orig_req,
                        orig_ip,
                        Some(job_id),
                        &format!(
                            "Trabajo #{} finalizado con error (exit_code={})",
                            job_id, exec_result.exit_code
                        ),
                    );
                }
            } else {
                info!("Job #{} ya no estaba en cola activa al finalizar.", job_id);
            }
        }

        // Despachar el siguiente trabajo si hay capacidad
        despachar(
            Arc::clone(&scheduler),
            event_logger,
            max_current,
            max_output_bytes,
            max_completed_jobs,
        );
    });
}

/// Mensaje al cliente según el resultado de `cancel` (operación, causa y acción: RNF-21)
fn mensaje_cancelacion(id: u32, outcome: CancelOutcome) -> String {
    match outcome {
        CancelOutcome::Canceled => format!("Job #{} cancelado correctamente\n", id),
        CancelOutcome::AlreadyCanceled => format!(
            "Job #{} ya estaba cancelado; no se realizó una nueva cancelación\n",
            id
        ),
        CancelOutcome::AlreadyFinished(estado) => format!(
            "Error: No se puede cancelar el Job #{}: ya está terminado (estado: {:?}). Consulta 'status {}' para ver su resultado\n",
            id, estado, id
        ),
        CancelOutcome::NotFound => format!(
            "Error: No se puede cancelar el Job #{}: no encontrado (no existe un trabajo con ese ID). Usa 'status' para ver los IDs disponibles\n",
            id
        ),
    }
}

fn despachar(
    scheduler: SharedScheduler,
    event_logger: EventLogger,
    max_current: usize,
    max_output_bytes: usize,
    max_completed_jobs: usize,
) {
    loop {
        let siguiente = {
            let mut sched = lock(&scheduler);
            let siguiente = sched.start_next_job_with_context(max_current);
            if siguiente.is_some() {
                persistir(&sched);
            }
            siguiente
        };
        match siguiente {
            Some((job_id, full_command, job_request_id, job_client_ip)) => {
                lanzar_job(
                    Arc::clone(&scheduler),
                    event_logger.clone(),
                    job_id,
                    job_request_id,
                    job_client_ip,
                    full_command,
                    max_current,
                    max_output_bytes,
                    max_completed_jobs,
                );
            }
            None => break,
        }
    }
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    // Inicializar el logger
    tracing_subscriber::fmt::init();

    // Inicializar tiempo de inicio
    let service_started_at = Instant::now();

    // Cargar configuración desde flags / variables de entorno / defaults
    let cfg = Config::from_env_and_args().unwrap_or_else(|err| {
        eprintln!("Error al cargar configuración: {}", err);
        std::process::exit(1);
    });

    info!(
        socket_path = %cfg.socket_path,
        tcp_enabled = %cfg.tcp_enabled,
        tcp_host = %cfg.tcp_host,
        tcp_port = %cfg.tcp_port,
        queue_cap = %cfg.queue_cap,
        max_current = %cfg.max_current,
        grace_ms = %cfg.grace_ms,
        data_dir = %cfg.data_dir,
        "Configuración cargada"
    );

    let socket_path = cfg.socket_path.clone();

    // Crear el directorio de datos si no existe
    if let Err(e) = fs::create_dir_all(&cfg.data_dir) {
        error!("Error al crear directorio de datos {}: {}", cfg.data_dir, e);
    }

    // Inicializar bitácora estructurada de eventos (A2-12)
    let event_logger = EventLogger::new(&cfg.data_dir).unwrap_or_else(|err| {
        eprintln!("Error al inicializar bitácora de eventos: {}", err);
        std::process::exit(1);
    });
    event_logger.info("service_started", None, None, "Demonio speedyG iniciado");

    // Eliminar el socket si quedó de una ejecución previa
    if fs::metadata(&socket_path).is_ok() {
        fs::remove_file(&socket_path)?;
    }

    let listener = UnixListener::bind(&socket_path)?;
    info!("Demonio speedyG escuchando en {}", socket_path);

    let tcp_listener = if cfg.tcp_enabled {
        let tcp = TcpListener::bind(cfg.tcp_addr()).await?;
        let real_addr = tcp.local_addr()?;
        info!("Demonio speedyG escuchando por TCP en {}", real_addr);
        Some(tcp)
    } else {
        info!("Listener TCP deshabilitado por configuración");
        None
    };

    let mut tcp_guard = TcpAccessGuard::new(
        cfg.tcp_allowlist.clone(),
        cfg.max_rejected_attempts,
        cfg.block_duration_secs,
    );

    // Scheduler compartido entre las conexiones. Se carga de SQLite/JSON.
    let mut sched = cargar_scheduler();
    sched.set_queue_cap(cfg.queue_cap);
    let scheduler: SharedScheduler = Arc::new(Mutex::new(sched));

    // Recuperación tras reinicio: Running -> Interrupted; Queued, permanece en cola.
    {
        let mut sched = lock(&scheduler);
        sched.recuperar_tras_reinicio();
        persistir(&sched);
    }
    // despachar los trabajos recuperados respetando el limite de concurrencia
    despachar(
        Arc::clone(&scheduler),
        event_logger.clone(),
        cfg.max_current,
        cfg.max_output_bytes,
        cfg.max_completed_jobs,
    );

    // Configurar escuchas de señales SIGINT (Ctrl+C) y SIGTERM
    let mut sigint = signal(SignalKind::interrupt())?;
    let mut sigterm = signal(SignalKind::terminate())?;

    // Bandera atómica para indicar que el demonio se está apagando y rechazar nuevos trabajos
    let shutting_down = Arc::new(AtomicBool::new(false));

    // Bucle principal selectivo entre aceptar conexiones o recibir señales de apagado
    let client_semaphore = Arc::new(tokio::sync::Semaphore::new(cfg.max_concurrent_clients));
    loop {
        tokio::select! {
            _ = sigint.recv() => {
                info!("Recibida señal SIGINT (Ctrl+C). Iniciando apagado limpio...");
                shutting_down.store(true, Ordering::SeqCst);
                break;
            }
            _ = sigterm.recv() => {
                info!("Recibida señal SIGTERM. Iniciando apagado limpio...");
                shutting_down.store(true, Ordering::SeqCst);
                break;
            }
            tcp_res = async {
                match tcp_listener.as_ref() {
                    Some(tcp) => tcp.accept().await,
                    None => std::future::pending().await,
                }
            } => {
                let (stream, peer_addr) = match tcp_res {
                    Ok(res) => res,
                    Err(e) => {
                        error!("Error al aceptar conexión TCP: {}", e);
                        continue;
                    }
                };
                // A3-09: validar IP de origen antes de leer datos y registrar rechazos sin volcar payload
                match tcp_guard.evaluate(&peer_addr, Instant::now()) {
                    AccessDecision::Allowed => {}
                    AccessDecision::Rejected {
                        attempts,
                        newly_blocked,
                        block_duration_secs,
                    } => {
                        let reason = if newly_blocked {
                            format!(
                                "Conexión TCP rechazada desde IP no autorizada {} (intento {}/{}); IP bloqueada temporalmente por {}s",
                                peer_addr.ip(),
                                attempts,
                                cfg.max_rejected_attempts,
                                block_duration_secs
                            )
                        } else {
                            format!(
                                "Conexión TCP rechazada desde IP no autorizada {} (intento {}/{})",
                                peer_addr.ip(),
                                attempts,
                                cfg.max_rejected_attempts
                            )
                        };
                        warn!("{}", reason);
                        let peer_ip_str = peer_addr.ip().to_string();
                    event_logger.warn_with_origin("tcp_connection_rejected", None, Some(&peer_ip_str), None, &reason);
                        drop(stream);
                        continue;
                    }
                    AccessDecision::TemporarilyBlocked { remaining_secs } => {
                        let reason = format!(
                            "Conexión TCP rechazada desde IP bloqueada temporalmente {} ({}s restantes)",
                            peer_addr.ip(),
                            remaining_secs
                        );
                        warn!("{}", reason);
                        let peer_ip_str = peer_addr.ip().to_string();
                    event_logger.warn_with_origin("tcp_connection_blocked", None, Some(&peer_ip_str), None, &reason);
                        drop(stream);
                        continue;
                    }
                }
                if shutting_down.load(Ordering::SeqCst) {
                    let mut stream = stream;
                    let _ = stream
                        .write_all(b"Error: El demonio se esta apagando, no se aceptan nuevos comandos.\n")
                        .await;
                    let _ = stream.shutdown().await;
                    continue;
                }

                try_spawn_client(
                    stream,
                    peer_addr.ip().to_string(),
                    &client_semaphore,
                    cfg.max_concurrent_clients,
                    Arc::clone(&scheduler),
                    event_logger.clone(),
                    service_started_at,
                    cfg.grace_ms,
                    cfg.max_current,
                    cfg.max_output_bytes,
                    cfg.max_completed_jobs,
                    cfg.max_message_bytes,
                    cfg.max_arguments,
                    cfg.max_argument_bytes,
                    cfg.idle_timeout_secs,
                )
                .await;
            }

            accept_res = listener.accept() => {
                let (stream, _) = match accept_res {
                    Ok(res) => res,
                    Err(e) => {
                        error!("Error al aceptar conexión del socket: {}", e);
                        continue;
                    }
                };

                // Si estamos en proceso de apagado, rechazamos nuevas solicitudes
                if shutting_down.load(Ordering::SeqCst) {
                    let mut stream = stream;
                    let _ = stream
                        .write_all(b"Error: El demonio se esta apagando, no se aceptan nuevos comandos.\n")
                        .await;
                    let _ = stream.shutdown().await;
                    continue;
                }

                try_spawn_client(
                    stream,
                    "unix".to_string(),
                    &client_semaphore,
                    cfg.max_concurrent_clients,
                    Arc::clone(&scheduler),
                    event_logger.clone(),
                    service_started_at,
                    cfg.grace_ms,
                    cfg.max_current,
                    cfg.max_output_bytes,
                    cfg.max_completed_jobs,
                    cfg.max_message_bytes,
                    cfg.max_arguments,
                    cfg.max_argument_bytes,
                    cfg.idle_timeout_secs,
                )
                .await;
            }
        }
    }

    // --- FASE DE APAGADO LIMPIO (Graceful Shutdown) ---
    info!("Ejecutando rutina de limpieza de cierre...");

    let running_targets: Vec<(u32, Option<u32>, Option<String>)> = {
        let mut sched = lock(&scheduler);
        let running_ids: Vec<u32> = sched
            .pending_jobs()
            .iter()
            .filter(|j| matches!(j.get_state(), JobState::Running))
            .map(|j| j.get_id())
            .collect();
        let mut targets = Vec::new();
        for id in running_ids {
            info!(
                "Terminando job activo #{} debido al cierre del demonio...",
                id
            );
            let orig_req = sched.get_job_request_id(id);
            let (outcome, pid_opt) = sched.try_cancel(id);
            if outcome == CancelOutcome::Canceled {
                targets.push((id, pid_opt, orig_req));
            }
        }
        persistir(&sched);
        targets
    };

    let mut kill_handles = Vec::new();
    for (id, pid_opt, orig_req) in running_targets {
        if let Some(pid) = pid_opt {
            let g_ms = cfg.grace_ms;
            let logger_kill = event_logger.clone();
            kill_handles.push(tokio::spawn(async move {
                info!(
                    "Enviando señal de terminación a grupo de job #{} (PID {})",
                    id, pid
                );
                let escalated = Executor::kill_process_group(pid, g_ms).await;
                if escalated {
                    logger_kill.warn(
                        "job_escalation_sigkill",
                        orig_req.as_deref(),
                        Some(id),
                        &format!(
                            "Trabajo #{} escalado a SIGKILL durante apagado del demonio",
                            id
                        ),
                    );
                }
            }));
        }
    }
    for handle in kill_handles {
        let _ = handle.await;
    }

    // Margen breve para que las tareas de lanzar_job completen wait_child y cosechen hijos
    tokio::time::sleep(std::time::Duration::from_millis(100)).await;

    // 2. Eliminar el archivo del socket Unix
    drop(tcp_listener);
    if fs::metadata(&socket_path).is_ok() {
        if let Err(e) = fs::remove_file(&socket_path) {
            error!(
                "Error al eliminar el archivo de socket {}: {}",
                socket_path, e
            );
        } else {
            info!("Archivo de socket {} eliminado correctamente.", socket_path);
        }
    }

    event_logger.info(
        "service_stopped",
        None,
        None,
        "Demonio speedyG detenido limpiamente",
    );
    info!("Demonio speedyG detenido de forma limpia.");
    Ok(())
}

#[cfg(test)]
mod tcp_access_tests {
    use super::*;

    #[test]
    fn empty_allowlist_permits_only_localhost() {
        let mut guard = TcpAccessGuard::new(Vec::new(), 3, 60);
        let local: SocketAddr = "127.0.0.1:40000".parse().unwrap();
        let lan: SocketAddr = "192.168.1.50:40001".parse().unwrap();
        let now = Instant::now();

        assert_eq!(guard.evaluate(&local, now), AccessDecision::Allowed);
        assert!(matches!(
            guard.evaluate(&lan, now),
            AccessDecision::Rejected {
                attempts: 1,
                newly_blocked: false,
                ..
            }
        ));
    }

    #[test]
    fn blocks_ip_temporarily_after_max_rejected_attempts() {
        let allow: Vec<IpNetwork> = vec!["192.168.1.0/24".parse().unwrap()];
        let mut guard = TcpAccessGuard::new(allow, 3, 30);
        let attacker: SocketAddr = "10.10.10.99:51234".parse().unwrap();
        let t0 = Instant::now();

        assert!(matches!(
            guard.evaluate(&attacker, t0),
            AccessDecision::Rejected {
                attempts: 1,
                newly_blocked: false,
                ..
            }
        ));
        assert!(matches!(
            guard.evaluate(&attacker, t0 + Duration::from_secs(1)),
            AccessDecision::Rejected {
                attempts: 2,
                newly_blocked: false,
                ..
            }
        ));
        assert!(matches!(
            guard.evaluate(&attacker, t0 + Duration::from_secs(2)),
            AccessDecision::Rejected {
                attempts: 3,
                newly_blocked: true,
                block_duration_secs: 30
            }
        ));
        assert!(matches!(
            guard.evaluate(&attacker, t0 + Duration::from_secs(5)),
            AccessDecision::TemporarilyBlocked { .. }
        ));
        assert!(matches!(
            guard.evaluate(&attacker, t0 + Duration::from_secs(33)),
            AccessDecision::Rejected {
                attempts: 1,
                newly_blocked: false,
                ..
            }
        ));
    }
}
