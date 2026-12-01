// src/scheduler.rs
use crate::state_machine::{new_job, Job, JobEvent, JobState};
use serde::{Deserialize, Serialize};
use std::collections::VecDeque;

use tracing::{info, warn};

/// Resultado de una solicitud de cancelación
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum CancelOutcome {
    /// Esta solicitud canceló el Job
    Canceled,
    /// El Job ya había sido cancelado por una solicitud anterior
    AlreadyCanceled,
    /// El Job ya terminó (Succeeded, Failed, ...) y no puede cancelarse
    AlreadyFinished(JobState),
    /// No existe un Job con ese ID
    NotFound,
}

/// Administrador de la cola de tareas y envio (?) hacia el Executor
#[derive(Debug, Serialize, Deserialize)]
pub struct Scheduler {
    next_id: u32,
    queue: VecDeque<Job>,
    history: Vec<Job>,
    queue_cap: usize,
}

impl Default for Scheduler {
    fn default() -> Self {
        Self::new()
    }
}

impl Scheduler {
    pub fn new() -> Self {
        Self {
            next_id: 1,
            queue: VecDeque::new(),
            history: Vec::new(),
            queue_cap: crate::config::DEFAULT_QUEUE_CAP,
        }
    }

    pub fn set_queue_cap(&mut self, capacity: usize) {
        self.queue_cap = capacity;
    }

    pub fn get_queue_cap(&self) -> usize {
        self.queue_cap
    }

    pub fn filter_jobs_by_state(&self, state_str: &str) -> Vec<&Job> {
        let target = state_str.to_lowercase();
        self.queue
            .iter()
            .chain(self.history.iter())
            .filter(|j| match j.get_state() {
                JobState::Queued => target == "queued" || target == "pending",
                JobState::Running => target == "running",
                JobState::Succeeded => target == "succeeded" || target == "success",
                JobState::Failed(_) => target == "failed",
                JobState::KillSignal(_) => target == "signaled" || target == "killed",
                JobState::Canceled => target == "canceled" || target == "cancelled",
                JobState::Interrupted => target == "interrupted",
            })
            .collect()
    }

    /// Asigna el request_id original a un trabajo (RNF-22)
    pub fn set_job_request_id(&mut self, id: u32, request_id: String) -> bool {
        if let Some(job) = self
            .queue
            .iter_mut()
            .chain(self.history.iter_mut())
            .find(|j| j.get_id() == id)
        {
            job.set_request_id(Some(request_id));
            true
        } else {
            false
        }
    }

    /// Obtiene el request_id original asociado a un trabajo (RNF-22)
    pub fn get_job_request_id(&self, id: u32) -> Option<String> {
        self.get_job(id)
            .and_then(|j| j.get_request_id().map(ToString::to_string))
    }

    /// Asigna la IP/origen del cliente original a un trabajo (A3-16)
    pub fn set_job_client_ip(&mut self, id: u32, client_ip: String) -> bool {
        if let Some(job) = self
            .queue
            .iter_mut()
            .chain(self.history.iter_mut())
            .find(|j| j.get_id() == id)
        {
            job.set_client_ip(Some(client_ip));
            true
        } else {
            false
        }
    }

    /// Obtiene la IP/origen del cliente original asociado a un trabajo (A3-16)
    pub fn get_job_client_ip(&self, id: u32) -> Option<String> {
        self.get_job(id)
            .and_then(|j| j.get_client_ip().map(ToString::to_string))
    }

    /// Asigna el PID del sistema operativo a un trabajo en ejecución
    pub fn set_job_pid(&mut self, id: u32, pid: u32) -> bool {
        if let Some(job) = self.queue.iter_mut().find(|j| j.get_id() == id) {
            job.set_pid(pid);
            true
        } else {
            if let Some(job) = self.history.iter_mut().find(|j| j.get_id() == id) {
                job.set_pid(pid);
            }
            false
        }
    }

    /// Reconstruye scheduler con datos leidos del disco para la persistencia.
    pub fn from_parts(next_id: u32, queue: VecDeque<Job>, history: Vec<Job>) -> Self {
        Self {
            next_id,
            queue,
            history,
            queue_cap: crate::config::DEFAULT_QUEUE_CAP,
        }
    }

    /// Siguiente ID asignado para no reutilizar tras el reinicio.
    pub fn next_id(&self) -> u32 {
        self.next_id
    }

    /// Encola un nuevo comando si hay espacio disponible
    pub fn add_job(&mut self, program: String, args: Vec<String>) -> Result<&Job, String> {
        let waiting = self
            .queue
            .iter()
            .filter(|job| matches!(job.get_state(), JobState::Queued))
            .count();
        if waiting >= self.queue_cap {
            let error = format!("Error al enviar '{}': la cola está llena (capacidad: {}). Espera a que se libere un espacio", program, self.queue_cap);
            warn!("{}", error);
            return Err(error);
        }
        let job = new_job(self.next_id, program, args, true);
        self.next_id += 1;
        self.queue.push_back(job);

        Ok(self.queue.back().unwrap())
    }

    /// Busca un Job por ID tanto en la cola activa como en el historial
    pub fn get_job(&self, id: u32) -> Option<&Job> {
        self.queue
            .iter()
            .chain(self.history.iter())
            .find(|j| j.get_id() == id)
    }

    /// Cancela un Job si aún está en la cola o ejecución.
    pub fn cancel_job(&mut self, id: u32) -> bool {
        let (outcome, _pid) = self.try_cancel(id);
        outcome == CancelOutcome::Canceled
    }

    /// Cancela un Job e informa el motivo cuando no es posible (RF-10, RF-26, RNF-21).
    pub fn try_cancel(&mut self, id: u32) -> (CancelOutcome, Option<u32>) {
        if self.queue.iter().all(|j| j.get_id() != id) {
            let outcome = match self.history.iter().find(|j| j.get_id() == id) {
                None => CancelOutcome::NotFound,
                Some(job) => match job.get_state() {
                    JobState::Canceled => CancelOutcome::AlreadyCanceled,
                    otro => CancelOutcome::AlreadyFinished(otro),
                },
            };
            return (outcome, None);
        }

        if let Some(pos) = self.queue.iter().position(|j| j.get_id() == id) {
            let mut job = self.queue.remove(pos).unwrap();
            let pid_si_corria = if matches!(job.get_state(), JobState::Running) {
                job.get_pid()
            } else {
                None
            };

            job.transition(JobEvent::Cancel);
            self.history.push(job);
            (CancelOutcome::Canceled, pid_si_corria)
        } else {
            (CancelOutcome::NotFound, None)
        }
    }

    /// Marca un proceso como running
    pub fn start_job(&mut self, id: u32) -> bool {
        if let Some(job) = self.queue.iter_mut().find(|j| j.get_id() == id) {
            job.transition(JobEvent::CapacityAvailable);
            true
        } else {
            false
        }
    }

    /// Inicia el siguiente trabajo si hay capacidad disponible
    pub fn start_next_job(&mut self, max_current: usize) -> Option<(u32, String)> {
        self.start_next_job_with_req(max_current)
            .map(|(id, cmd, _req_id)| (id, cmd))
    }

    /// Inicia el siguiente trabajo devolviendo `request_id` y `client_ip` originales (A3-16 / RNF-22)
    pub fn start_next_job_with_context(
        &mut self,
        max_current: usize,
    ) -> Option<(u32, String, Option<String>, Option<String>)> {
        let running = self
            .queue
            .iter()
            .filter(|job| matches!(job.get_state(), JobState::Running))
            .count();
        if running >= max_current {
            return None;
        }

        let job = self
            .queue
            .iter_mut()
            .find(|job| matches!(job.get_state(), JobState::Queued))?;
        let id = job.get_id();
        let command = job.get_command_line();
        let req_id = job.get_request_id().map(ToString::to_string);
        let client_ip = job.get_client_ip().map(ToString::to_string);

        job.transition(JobEvent::CapacityAvailable);

        Some((id, command, req_id, client_ip))
    }

    /// Inicia el siguiente trabajo devolviendo también su `request_id` original (RNF-22)
    pub fn start_next_job_with_req(
        &mut self,
        max_current: usize,
    ) -> Option<(u32, String, Option<String>)> {
        let running = self
            .queue
            .iter()
            .filter(|job| matches!(job.get_state(), JobState::Running))
            .count();
        if running >= max_current {
            return None;
        }

        let job = self
            .queue
            .iter_mut()
            .find(|job| matches!(job.get_state(), JobState::Queued))?;
        let id = job.get_id();
        let command = job.get_command_line();
        let req_id = job.get_request_id().map(ToString::to_string);

        job.transition(JobEvent::CapacityAvailable);

        Some((id, command, req_id))
    }

    /// Completa la ejecución de un trabajo y actualiza la FSM
    pub fn complete_job(
        &mut self,
        id: u32,
        exit_code: i32,
        stdout: String,
        stderr: String,
        output_truncated: bool,
        max_completed_jobs: usize,
    ) -> bool {
        if let Some(pos) = self.queue.iter().position(|j| j.get_id() == id) {
            let mut job = self.queue.remove(pos).unwrap();

            job.transition(JobEvent::Completed(exit_code));
            job.set_output(stdout, stderr, output_truncated);

            self.history.push(job);

            while self.history.len() > max_completed_jobs {
                let oldest = self
                    .history
                    .iter()
                    .enumerate()
                    .filter(|(_, job)| job.get_finished_at().is_some())
                    .min_by_key(|(_, job)| job.get_finished_at())
                    .map(|(index, _)| index);

                if let Some(index) = oldest {
                    self.history.remove(index);
                } else {
                    break;
                }
            }
            true
        } else {
            false
        }
    }

    pub fn pending_jobs(&self) -> Vec<&Job> {
        self.queue.iter().collect()
    }

    pub fn history_jobs(&self) -> Vec<&Job> {
        self.history.iter().collect()
    }

    pub fn recuperar_tras_reinicio(&mut self) -> Vec<u32> {
        let mut por_relanzar = Vec::new();
        let mut restantes = VecDeque::new();

        while let Some(mut job) = self.queue.pop_front() {
            job.transition(JobEvent::ServiceRestarted);

            match job.get_state() {
                JobState::Queued => {
                    info!(
                        "Recuperación: Job #{} sigue en cola; se relanzará",
                        job.get_id()
                    );
                    por_relanzar.push(job.get_id());
                    restantes.push_back(job);
                }

                JobState::Interrupted => {
                    warn!(
                        "Recuperación: Job #{} estaba Running; se marca Interrupted",
                        job.get_id()
                    );
                    self.history.push(job);
                }

                otro => {
                    warn!(
                        "Recuperación: Job #{} en cola con estado {:?}; se mueve al historial",
                        job.get_id(),
                        otro
                    );
                    self.history.push(job);
                }
            }
        }

        self.queue = restantes;
        por_relanzar
    }
}
