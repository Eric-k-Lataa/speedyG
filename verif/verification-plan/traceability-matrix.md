## Requisitos funcionales

| Req ID | Descripción breve | Prioridad | Método | Caso(s) | Evidencia | Resultado | Defecto/Excepción |
|:-------|:------------------|:---------:|:------:|:--------|:----------|:---------:|:------------------|
| RF-01 | Enviar trabajo e ID único | Alta | Prueba | TC-001 | resultado + log | PASS | N/A |
| RF-02 | Validar solicitud con mensaje útil | Alta | Prueba | TC-001 | resultado + log | PASS | N/A |
| RF-03 | Mantener una cola | Alta | Prueba | TC-002 | status-samples + resumen | PASS | N/A |
| RF-04 | Procesos independientes | Alta | Prueba | TC-001, TC-002 | estados + log | PASS | N/A |
| RF-05 | Límite de concurrencia | Alta | Prueba | TC-002 | timeline + ps/log | PASS | N/A |
| RF-06 | Estados de un trabajo | Alta | Prueba | TC-003 | timeline + log | PASS | N/A |
| RF-07 | Registrar tiempos y código de salida | Alta | Prueba | TC-003, TC-006 | resultado + log | PASS | N/A |
| RF-08 | Consultar estado y metadatos por ID | Alta | Prueba | TC-004 | estados + log | PASS | N/A |
| RF-09 | Listar trabajos con filtro por estado | Alta | Prueba | TC-004 | estados + log | PASS | N/A |
| RF-10 | Cancelar en cola o en ejecución | Alta | Prueba | TC-005 | estados + señal | PASS | N/A |
| RF-11 | Capturar y consultar stdout y stderr por separado | Alta | Prueba | TC-006 | resultado + log | PASS | N/A |
| RF-12 | Conservar metadatos tras reiniciar | Alta | Prueba | TC-007 | resultado + log | PASS | N/A |
| RF-13 | Recuperar historial y marcar interrumpidos al arrancar | Alta | Prueba | TC-007 | resultado + log | PASS | N/A |
| RF-14 | Bitácora de eventos con marca temporal e ID de trabajo | Alta | Prueba/Inspección | TC-005 | `events.jsonl` + `events-extracto.txt` (run `20261128-180939-46875`, 2026-11-28) | PASS | N/A |
| RF-15 | Inicio y cierre controlados, sin aceptar trabajos al cerrar | Alta | Prueba | TC-009 | resultado + log | Pendiente | Esperando a Uriel |
| RF-16 | Configuración: directorio de datos, límite, interfaz y puerto | Alta | Prueba/Inspección | TC-013 | log de arranque + stderr con `SPEEDYG_QUEUE_CAP=0` | Pendiente | — |
| RF-17 | Ayuda de uso y códigos de salida del cliente | Alta | Prueba/Inspección | TC-015 | salida de `help` + códigos | Pendiente | — |
| RF-18 | Operación remota con protocolo documentado | Alta | Prueba/Demo | TC-010 | `health.txt`, `submit.txt`, `status-remote.txt`, `list.txt`, `cancel.txt`, `ops.txt` (run `20261130-235455-4726`, 2026-11-30) | PASS | N/A |
| RF-19 | Misma semántica local y remota | Alta | Prueba/Demo | TC-010 | `transport-comparison.txt`, `status-local.txt` (run `20261130-235455-4726`, 2026-11-30) | PASS | N/A |
| RF-20 | Solo LAN/VPN autorizada | Crítica | Prueba/Análisis | TC-011 | `acceso-denegado.txt`, `acceso-autorizado.txt`, `remoto-denegado.txt`, `remoto-autorizado.txt`, `denied-daemon.log` (run `20261201-010011-7812`, 2026-12-01) | PASS | N/A |
| RF-21 | Protocolo delimitado, tolera lecturas/escrituras parciales | Alta | Prueba | TC-012 | `probes.txt`, `*.resp`, `daemon.log` (run `20261129-191206-8478`, 2026-11-29) | PASS | N/A |
| RF-22 | Desconexión de cliente sin afectar servicio ni trabajos | Alta | Prueba | TC-012, TC-019 | `job-after.txt`, `daemon.log` (TC-012, run `20261129-191206-8478`, 2026-11-29); `long-final.txt`, `close-wait.txt`, `daemon-clean.log` (TC-019, run `20261201-020555-9635`, 2026-12-01) | PASS | N/A |
| RF-23 | Rechazar y registrar solicitudes que excedan límites | Crítica | Prueba | TC-016, TC-005 | rejection.txt + daemon.log; `events.jsonl` (`request_rejected`, run `20261128-180939-46875`, 2026-11-28) | PASS | N/A |
| RF-24 | Resumen de salud: activo, en ejecución, en cola, errores | Alta | Prueba | TC-013 | `health-idle.txt`, `health-after-failure.txt`, `health-load.txt`, `health-tcp.txt`, `health-end.txt` (run `20261201-025631-15133`, 2026-12-01) | PASS | OBS-01 (TC-013): `recent_errors` solo incluye registros `WARN` |
| RF-25 | Rechazo explícito con cola llena, sin bloquear ni perder trabajos | Crítica | Prueba | TC-016 | rejection.txt + status antes/después | PASS | N/A |
| RF-26 | Cancelaciones concurrentes con estado final coherente | Crítica | Prueba | TC-017 | respuestas + estado final | PASS | N/A |
| RF-27 | Solicitud duplicada sin estados contradictorios | Crítica | Prueba | TC-018 | respuestas + status | PASS | N/A |
| RF-28 | Desconexión durante solicitud con estado coherente | Crítica | Prueba | TC-019 | `outcomes.txt`, `c-jobs.txt`, `all-ids.txt`, `aborts.txt`, `daemon-clean.log` (run `20261201-020555-9635`, 2026-12-01) | PASS | N/A |
| RF-29 | Terminación inesperada del hijo: detectar, liberar y registrar | Crítica | Prueba | TC-020 | estados + ps + log | Pendiente | Esperando a Uriel |
| RF-30 | Escalamiento de cancelación documentado y verificable | Crítica | Prueba | TC-021 | señales + estados + log | Pendiente | — |

## Requisitos no funcionales

| Req ID | Descripción breve | Prioridad | Método | Caso(s) | Evidencia | Resultado | Defecto/Excepción |
|:-------|:------------------|:---------:|:------:|:--------|:----------|:---------:|:------------------|
| RNF-01 | Compilar y ejecutar en Linux declarado | Alta | Prueba | TC-014 | `environment.txt` + `clone-environment.txt` | PASS | N/A |
| RNF-02 | Construcción reproducible desde clon limpio | Alta | Prueba/Inspección | TC-014 | `clone-info.txt` + `build.log` + `dependencies.log` | PASS | N/A |
| RNF-03 | Sin privilegios de root | Alta | Prueba | TC-014 | `id.txt` (`id -u`) + log | PASS | N/A |
| RNF-04 | Con límite 3, al menos 3 trabajos simultáneos | Alta | Prueba | TC-002 | ps-samples + resumen | PASS | N/A |
| RNF-05 | Consulta de estado ≤ 1 s con 100 trabajos | Alta | Prueba | TC-004 | tiempos medidos | PASS | N/A |
| RNF-06 | Soportar al menos 500 registros sin pérdida | Alta | Prueba | TC-007 | conteo antes/después de reiniciar | PASS | N/A |
| RNF-07 | La cola no inicia más procesos que el límite | Alta | Prueba | TC-002 | ps-samples + resumen | PASS | N/A |
| RNF-08 | Solicitud inválida o desconexión no termina el servicio | Alta | Prueba | TC-008 | resultado + log | Pendiente | — |
| RNF-09 | Terminación anormal de un trabajo no afecta a otros | Crítica | Prueba | TC-008 | log + estados | Pendiente | — |
| RNF-10 | Tras reiniciar, no reportar RUNNING un proceso no controlado | Alta | Prueba | TC-007 | resultado + log | PASS | N/A |
| RNF-11 | Escritura de archivos persistentes sin estado parcial | Alta | Prueba | TC-007, TC-022 | resultado + log | BLOCKED | FALTA VERIFICAR TC-022 |
| RNF-12 | No escuchar en interfaces públicas por defecto | Crítica | Prueba/Inspección | TC-011 | `bind-defecto.txt`, `config-rechazada.txt` (run `20261201-010011-7812`, 2026-12-01) | PASS | N/A |
| RNF-13 | Acceso remoto limitado a localhost, subred privada o VPN | Crítica | Prueba | TC-011 | `bind-privado.txt`, `network.txt`, `acceso-denegado.txt` (run `20261201-010011-7812`, 2026-12-01) | PASS | OBS-01 (IP pública en allow-list) corregida en código; la corrida PASS conserva el comportamiento anterior |
| RNF-14 | Validar longitud y formato de mensajes de red | Alta | Prueba | TC-012 | `invalid-*.resp`, `proto-*.resp`, `daemon.log` (run `20261129-191206-8478`, 2026-11-29) | PASS | N/A |
| RNF-15 | Registros sin secretos | Alta | Inspección | TC-005 (`events.jsonl`); revisión de `daemon.log` y código (propuesto) | grep + revisión documentada en TC-005 §9 (run `20261128-180939-46875`, 2026-11-28) | PASS (parcial) | `events.jsonl` revisado; faltan `daemon.log`, código y confirmación humana |
| RNF-16 | Mínimo privilegio y modelo de amenazas básico | Alta | Inspección | `docs/technical-guide/threat-model.md` (A3-15, issue #125) | documento + `id.txt` (TC-014, run `20261128-230022-33649`) | PASS (parcial) | Documento redactado, sin revisor independiente. Faltan `stat` del socket y del directorio de datos, y el uid del daemon (threat-model §8.3). Riesgos R-04 a R-10 |
| RNF-17 | Módulos con responsabilidades identificables | Alta | Inspección | revisión de `src/` | estructura del repositorio | PASS | N/A |
| RNF-18 | Interfaces públicas y decisiones documentadas | Alta | Inspección | ADR + guías | documentos | PASS | N/A |
| RNF-19 | Compilar sin advertencias nuevas | Alta | Prueba | TC-014 | `build.log`, `warnings.txt`, `clippy.log` | PASS | N/A |
| RNF-20 | Pruebas con un único comando documentado | Alta | Prueba | TC-014 | `commands.txt` (`make verify` definido y documentado) + `test.log` | PASS | N/A |
| RNF-21 | Errores con operación, causa y acción sugerida | Alta | Prueba | TC-015, TC-016 | `*.err`, `exits.txt` (TC-015, run `20261201-023742-12149`, 2026-12-01); mensajes capturados (TC-016) | PASS | N/A |
| RNF-22 | Bitácora que correlaciona solicitud con trabajo | Alta | Prueba | TC-005 | `events.jsonl` + `events-extracto.txt` (run `20261128-180939-46875`, 2026-11-28) | PASS | N/A |
| RNF-23 | Guía de usuario suficiente sin asistencia | Alta | Prueba/Demo | TC-015 | sección «Prueba con una persona ajena» de `docs/user-guide/README.md` + G1 a G8 (run `20261201-023742-12149`, 2026-12-01) | PASS (parcial) | OBS-02 (TC-015): el registro de la persona ajena está fechado `30-10-2026`; confirmar |
| RNF-24 | Protocolo con mensajes fragmentados y solicitudes secuenciales | Alta | Prueba | TC-012 | `frag-*.resp`, `seq-*.resp`, `probes.txt` (run `20261129-191206-8478`, 2026-11-29) | PASS | N/A |
| RNF-25 | Liberar sockets y procesos hijos al cerrar | Alta | Prueba | TC-009 | ps + ss + log | Pendiente | — |
| RNF-26 | Demostración solo en red privada o VPN | Crítica | Inspección/Demo | TC-010, TC-011 | `network.txt` + `environment.txt` (TC-010, run `20261130-235455-4726`, 2026-11-30); `bind-privado.txt` + `network.txt` (TC-011, run `20261201-010011-7812`, 2026-12-01) | PASS | N/A |
| RNF-27 | Transiciones consistentes ante concurrencia, sin regresiones | Crítica | Prueba | TC-017 | estados + log | PASS | — |
| RNF-28 | Actualizaciones persistentes atómicas o recuperables | Crítica | Prueba | TC-022 | archivos antes/después + log | Pendiente | — |
| RNF-29 | Backpressure o rechazo explícito en límites | Crítica | Prueba | TC-016 | rejection.txt + recovery.txt | PASS | — |
| RNF-30 | Sin procesos huérfanos tras cierre o falla | Crítica | Prueba | TC-020, TC-021, TC-009 | ps + log | Pendiente | — |
| RNF-31 | Recuperación distingue pendientes, terminados e interrumpidos | Crítica | Prueba | TC-007, TC-022 | estados antes/después | BLOCKED | Falta 022 |
| RNF-32 | Compatibilidad de versión del protocolo | Alta | Prueba | TC-023 | `M-01.resp` … `M-09.resp` + `daemon.log` | PASS | N/A |
| RNF-33 | Liberación de memoria, procesos, archivos y sockets bajo estrés | Alta | Prueba | TC-024 | fds + procesos + memoria | Pendiente | — |
| RNF-34 | Decisiones de seguridad/consistencia con análisis de riesgo y prueba | Alta | Inspección | ADR-06 + `threat-model.md` + `project-management/risk register.md` | documentos | PASS (parcial) | Cada amenaza enlaza su TC; T-02 no tiene TC y T-05 depende de TC-025 (KNOWN-FAIL). Sin revisor independiente |

## Cobertura por caso

| Caso | Título | Requisitos | Script | Estado |
|:-----|:-------|:-----------|:-------|:-------|
| TC-001 | Enviar trabajo válido | RF-01, RF-02, RF-04 | `TC-001.sh` | PASS |
| TC-002 | Cola y límite de concurrencia | RF-03, RF-05, RNF-04, RNF-07 | `TC-002.sh` | PASS |
| TC-003 | Estados y tiempos | RF-06, RF-07 | `TC-003.sh` | PASS |
| TC-004 | Consultar y listar | RF-08, RF-09, RNF-05 | `TC-004.sh` | PASS |
| TC-005 | Cancelar en cola y ejecución | RF-10, RNF-21, RNF-30, RF-14, RF-23, RNF-15, RNF-22 | `TC-005.sh` | PASS |
| TC-006 | Capturar stdout/stderr y código | RF-11, RF-07 | `TC-006.sh` | PASS |
| TC-007 | Reinicio y recuperación | RF-12, RF-13, RNF-06, RNF-10, RNF-11, RNF-31 | `TC-007.sh` | PASS |
| TC-008 | Aislamiento de fallo | RNF-08, RNF-09 | `TC-008.sh` | Pendiente |
| TC-009 | Cierre controlado | RF-15, RNF-25, RNF-30 | `TC-009.sh` | PASS |
| TC-010 | Flujo remoto completo en LAN/VPN | RF-18, RF-19, RNF-26 | `TC-010.sh` | PASS |
| TC-011 | Restricción de red | RF-20, RNF-12, RNF-13 | `TC-011.sh` | PASS |
| TC-012 | Fragmentación y desconexión | RF-21, RF-22, RNF-14, RNF-24 | `TC-012.sh` | PASS |
| TC-013 | Configuración y salud | RF-16, RF-24 | `TC-013.sh` | PASS |
| TC-014 | Construcción reproducible desde clon limpio | RNF-01, RNF-02, RNF-03, RNF-19, RNF-20 | `TC-014.sh` | PASS |
| TC-015 | Usabilidad documental | RF-17, RNF-21, RNF-23 | `TC-015.sh` | PASS |
| TC-016 | Saturación de cola y rechazo explícito | RF-23, RF-25, RNF-21, RNF-29 | `TC-016.sh` | PASS |
| TC-017 | Cancelaciones concurrentes | RF-26, RNF-27 | `TC-017.sh` | PASS |
| TC-018 | Solicitud duplicada | RF-27, RNF-27 | `TC-018.sh` | PASS |
| TC-019 | Desconexión durante una solicitud | RF-28, RF-22 | `TC-019.sh` | PASS |
| TC-020 | Terminación inesperada del hijo | RF-29, RNF-30 | `TC-020.sh` | BLOCKED |
| TC-021 | Escalamiento de cancelación | RF-30, RNF-30 | `TC-021.sh` | BLOCKED |
| TC-022 | Interrupción durante persistencia | RNF-11, RNF-28, RNF-31 | `TC-022.sh` | BLOCKED |
| TC-023 | Compatibilidad de protocolo | RNF-32 | `TC-023.sh` | PASS |
| TC-024 | Liberación de recursos bajo carga | RNF-33 | `TC-024.sh` | PASS |

TC-013 (run `20261201-025631-15133`) y TC-015 (run `20261201-023742-12149`) ya tienen ejecución en PASS; falta un verificador independiente. En TC-013, la primera corrida (`20261201-023655-11475`) terminó en BLOCKED por la comprobación E2 del script, corregida después.

`PASS (CI)` indica que el caso pasó en la ejecución de CI (run-id `20261127-184647-18977`, commit `d865e6a`, `ubuntu-latest`). TC-014 queda pendiente de ejecutarse sobre la etiqueta `v1.0.0-rc1` y de la reproducción por un integrante distinto del autor.

## Decisiones pendientes

1. **RNF-06** (500 registros): el plan oficial no define caso. Se propone cubrirlo dentro de TC-007.
2. **RF-14, RNF-22** (bitácora): el plan oficial no define caso. Se evalúan `events.jsonl` dentro de TC-005 (PASS, 2026-11-28).
3. **RNF-15** se evalúa en TC-005 sobre `events.jsonl`; faltan `daemon.log`, el código y la confirmación humana de la revisión. **RNF-16 y RNF-34** usan `docs/technical-guide/threat-model.md` y el registro de riesgos como evidencia (A3-15); **RNF-17 y RNF-18**: son de inspección documental, falta decidir qué documento sirve de evidencia.
4. **RNF-19, RNF-20**: se cubren con TC-014 (`make build`, `make clippy`, `make test`; `make verify` definido y documentado).
5. **TC-019** ya tiene redactor y ejecución (PASS, run `20261201-020555-9635`); falta un verificador independiente.
