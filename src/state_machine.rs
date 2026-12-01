use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use std::fmt;
use tracing::warn;

pub const EXIT_INTERRUMPIDO: i32 = -1;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum JobState {
    Queued,
    Running,
    Succeeded,
    Failed(i32),     // Guarda el codigo de error
    KillSignal(i32), // Guarda la señal que mato al proceso
    Canceled,
    Interrupted,
}

impl JobState {
    pub fn to_db(self) -> &'static str {
        match self {
            JobState::Queued => "Queued",
            JobState::Running => "Running",
            JobState::Succeeded => "Succeeded",
            JobState::Failed(_) => "Failed",
            JobState::KillSignal(_) => "KillSignal",
            JobState::Canceled => "Canceled",
            JobState::Interrupted => "Interrupted",
        }
    }

    pub fn from_db(state: &str, exit_code: Option<i32>) -> Option<JobState> {
        match state {
            "Queued" => Some(JobState::Queued),
            "Running" => Some(JobState::Running),
            "Succeeded" => Some(JobState::Succeeded),
            "Failed" => Some(JobState::Failed(exit_code.unwrap_or(EXIT_INTERRUMPIDO))),
            "KillSignal" => Some(JobState::KillSignal(exit_code.unwrap_or(EXIT_INTERRUMPIDO))),
            "Canceled" => Some(JobState::Canceled),
            "Interrupted" => Some(JobState::Interrupted),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
pub enum JobEvent {
    CapacityAvailable,
    Completed(i32),
    KillSignal(i32),
    Cancel,
    ServiceRestarted,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Job {
    id: u32,
    #[serde(default)]
    request_id: Option<String>,
    #[serde(default)]
    client_ip: Option<String>,
    program: String,
    args: Vec<String>,
    state: JobState,
    exit_code: Option<i32>,
    stdout: Option<String>,
    stderr: Option<String>,
    #[serde(default)]
    output_truncated: bool,
    pid: Option<u32>,
    received_at: DateTime<Utc>,
    started_at: Option<DateTime<Utc>>,
    finished_at: Option<DateTime<Utc>>,
}

pub fn new_job(id: u32, program: String, args: Vec<String>, waiting: bool) -> Job {
    let state = if waiting {
        JobState::Queued
    } else {
        JobState::Running
    };

    let now = Utc::now();
    Job {
        id,
        request_id: None,
        client_ip: None,
        program,
        args,
        state,
        exit_code: None,
        stdout: None,
        stderr: None,
        output_truncated: false,
        pid: None,
        received_at: now,
        started_at: if !waiting { Some(now) } else { None },
        finished_at: None,
    }
}

fn indent_text(text: &str) -> String {
    text.lines()
        .map(|line| format!("    │ {}", line))
        .collect::<Vec<_>>()
        .join("\n")
}

impl fmt::Display for Job {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let received = self.received_at.format("%Y-%m-%d %H:%M:%S UTC");
        let started = self
            .started_at
            .map(|t| t.format("%Y-%m-%d %H:%M:%S UTC").to_string())
            .unwrap_or_else(|| "Pendiente".to_string());
        let finished = self
            .finished_at
            .map(|t| t.format("%Y-%m-%d %H:%M:%S UTC").to_string())
            .unwrap_or_else(|| "En curso / No finalizado".to_string());

        let exit_info = match self.exit_code {
            Some(code) => format!(" (exit code: {})", code),
            None => String::new(),
        };

        writeln!(
            f,
            "Job #{}: {}{} [{:?}]{}\n  ├─ Recibido:  {}\n  ├─ Iniciado:  {}\n  └─ Finalizado: {}",
            self.id,
            self.program,
            if self.args.is_empty() {
                String::new()
            } else {
                format!(" {}", self.args.join(" "))
            },
            self.state,
            exit_info,
            received,
            started,
            finished
        )?;

        if let Some(ref out) = self.stdout {
            if !out.is_empty() {
                writeln!(f, "  [stdout]:\n{}", indent_text(out))?;
            }
        }

        if let Some(ref err) = self.stderr {
            if !err.is_empty() {
                writeln!(f, "  [stderr]:\n{}", indent_text(err))?;
            }
        }
        if self.output_truncated {
            writeln!(f, "  [salida truncada: se alcanzó el límite máximo]")?;
        }
        Ok(())
    }
}

impl Job {
    pub fn summary_string(&self) -> String {
        let args_str = if self.args.is_empty() {
            String::new()
        } else {
            format!(" {}", self.args.join(" "))
        };

        match self.exit_code {
            Some(code) => format!(
                "Job #{}: {}{} [{:?}] (exit code: {})",
                self.id, self.program, args_str, self.state, code
            ),
            None => format!(
                "Job #{}: {}{} [{:?}]",
                self.id, self.program, args_str, self.state
            ),
        }
    }

    pub fn set_request_id(&mut self, request_id: Option<String>) {
        self.request_id = request_id;
    }

    pub fn get_request_id(&self) -> Option<&str> {
        self.request_id.as_deref()
    }

    pub fn set_client_ip(&mut self, client_ip: Option<String>) {
        self.client_ip = client_ip;
    }

    pub fn get_client_ip(&self) -> Option<&str> {
        self.client_ip.as_deref()
    }

    pub fn set_output(&mut self, stdout: String, stderr: String, output_truncated: bool) {
        self.stdout = Some(stdout);
        self.stderr = Some(stderr);
        self.output_truncated = output_truncated;
    }

    pub fn set_pid(&mut self, pid: u32) {
        self.pid = Some(pid);
    }

    pub fn finish_execution(&mut self, exit_code: i32, stdout: String, stderr: String) -> bool {
        if matches!(self.state, JobState::Canceled) {
            return false;
        }

        self.exit_code = Some(exit_code);
        self.stdout = Some(stdout);
        self.stderr = Some(stderr);
        self.finished_at = Some(Utc::now());

        self.state = if exit_code == 0 {
            JobState::Succeeded
        } else {
            JobState::Failed(exit_code)
        };

        true
    }

    #[allow(clippy::too_many_arguments)]
    pub fn from_parts(
        id: u32,
        program: String,
        args: Vec<String>,
        state: JobState,
        exit_code: Option<i32>,
        stdout: Option<String>,
        stderr: Option<String>,
        output_truncated: bool,
        pid: Option<u32>,
        received_at: DateTime<Utc>,
        started_at: Option<DateTime<Utc>>,
        finished_at: Option<DateTime<Utc>>,
    ) -> Job {
        Job {
            id,
            request_id: None,
            client_ip: None,
            program,
            args,
            state,
            exit_code,
            stdout,
            stderr,
            output_truncated,
            pid,
            received_at,
            started_at,
            finished_at,
        }
    }

    pub fn get_id(&self) -> u32 {
        self.id
    }

    pub fn get_program(&self) -> &str {
        &self.program
    }

    pub fn get_state(&self) -> JobState {
        self.state
    }

    pub fn get_args(&self) -> &Vec<String> {
        &self.args
    }

    pub fn get_exit_code(&self) -> Option<i32> {
        self.exit_code
    }

    pub fn get_stdout(&self) -> Option<&String> {
        self.stdout.as_ref()
    }

    pub fn get_stderr(&self) -> Option<&String> {
        self.stderr.as_ref()
    }

    pub fn get_output_truncated(&self) -> bool {
        self.output_truncated
    }

    pub fn get_pid(&self) -> Option<u32> {
        self.pid
    }

    pub fn get_received_at(&self) -> DateTime<Utc> {
        self.received_at
    }

    pub fn get_started_at(&self) -> Option<DateTime<Utc>> {
        self.started_at
    }

    pub fn get_finished_at(&self) -> Option<DateTime<Utc>> {
        self.finished_at
    }

    pub fn get_command_line(&self) -> String {
        if self.args.is_empty() {
            self.program.clone()
        } else {
            format!("{} {}", self.program, self.args.join(" "))
        }
    }

    pub fn transition(&mut self, event: JobEvent) {
        let now = Utc::now();
        match (self.state, event) {
            (JobState::Queued, JobEvent::CapacityAvailable) => {
                self.state = JobState::Running;
                self.started_at = Some(now);
            }
            (JobState::Queued, JobEvent::Cancel) => {
                self.state = JobState::Canceled;
                self.finished_at = Some(now);
            }
            (JobState::Running, JobEvent::Completed(code)) => {
                self.exit_code = Some(code);
                self.finished_at = Some(now);
                if code == 0 {
                    self.state = JobState::Succeeded;
                } else {
                    self.state = JobState::Failed(code);
                }
            }
            (JobState::Running, JobEvent::KillSignal(sig)) => {
                self.exit_code = Some(sig);
                self.finished_at = Some(now);
                self.state = JobState::KillSignal(sig);
            }
            (JobState::Running, JobEvent::Cancel) => {
                self.state = JobState::Canceled;
                self.finished_at = Some(now);
            }
            (JobState::Running, JobEvent::ServiceRestarted) => {
                self.state = JobState::Interrupted;
                self.finished_at = Some(now);
            }
            (JobState::Queued, JobEvent::ServiceRestarted) => {}
            (
                JobState::Succeeded
                | JobState::Failed(_)
                | JobState::Canceled
                | JobState::Interrupted,
                JobEvent::ServiceRestarted,
            ) => {}
            _ => warn!(
                "Transición de estado inválida: {:?} + {:?}",
                self.state, event
            ),
        }
    }
}

impl Job {
    pub fn format_output(&self, channel: Option<&str>) -> Result<String, String> {
        if matches!(self.state, JobState::Queued | JobState::Running)
            && self.stdout.is_none()
            && self.stderr.is_none()
        {
            return Err(format!(
                "Error: El trabajo #{} aún no tiene salida disponible (estado: {})\n",
                self.id,
                self.state.to_db()
            ));
        }

        let out_str = self.stdout.as_deref().unwrap_or("");
        let err_str = self.stderr.as_deref().unwrap_or("");
        let trunc_note = if self.output_truncated {
            "\n[salida truncada por max_output_bytes]"
        } else {
            ""
        };

        match channel {
            Some("stdout") => Ok(format!("{}{}\n", out_str, trunc_note)),
            Some("stderr") => Ok(format!("{}{}\n", err_str, trunc_note)),
            None => Ok(format!(
                "job_id={}\nstate={}\noutput_truncated={}\n=== STDOUT ===\n{}\n=== STDERR ===\n{}\n",
                self.id,
                self.state.to_db(),
                self.output_truncated,
                out_str,
                err_str
            )),
            Some(_) => Err("Error: Canal inválido; use 'stdout' o 'stderr'\n".to_string()),
        }
    }
}
