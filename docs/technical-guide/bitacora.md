# Bitácora estructurada de eventos (`events.jsonl`)

El demonio `speedyG` registra de forma persistente los eventos operativos y transiciones de ciclo de vida en el archivo `<data_dir>/events.jsonl` (por defecto `/tmp/speedyg-data/events.jsonl`).

## Formato JSONL y persistencia

- **Formato:** JSON Lines (**JSONL**), donde cada línea es un objeto JSON independiente codificado en UTF-8 y terminado en `\n`.
- **Sincronización:** Cada evento se escribe en modo *append* y ejecuta `flush` inmediato a disco para evitar pérdida de registros ante caídas o reinicios abruptos del servicio.
- **Correlación (`RNF-22`):** Toda solicitud entrante recibe un identificador único (`req-<n>`). Cuando la solicitud encola un trabajo, ese mismo `request_id` se asocia al trabajo y se propaga en todos sus eventos posteriores (`job_queued`, `job_started`, `job_finished`, `job_error` y `job_canceled_completed`).

## Esquema de campos

| Campo | Tipo | Obligatorio | Descripción |
| :--- | :--- | :--- | :--- |
| `timestamp` | `string` (RFC 3339 UTC) | Sí | Fecha y hora exacta en UTC en que se emitió el evento. |
| `level` | `string` | Sí | Nivel de severidad del evento: `INFO`, `WARN` o `ERROR`. |
| `event` | `string` | Sí | Nombre identificador del evento ocurrido. |
| `request_id` | `string` | Condicional | Identificador de correlación (`req-<n>`) presente en todos los eventos derivados de una solicitud o trabajo. |
| `job_id` | `number` | Condicional | Identificador numérico del trabajo afectado (presente en eventos de ciclo de vida de trabajos). |
| `message` | `string` | Sí | Mensaje descriptivo con el contexto del evento (`exit_code`, motivo de rechazo, señal enviada, etc.). |

## Catálogo de eventos

| Evento | Nivel | Campos asociados | Descripción |
| :--- | :--- | :--- | :--- |
| `service_started` | `INFO` | `timestamp`, `level`, `event`, `message` | Arranque inicial del demonio `speedyG`. |
| `service_stopped` | `INFO` | `timestamp`, `level`, `event`, `message` | Apagado controlado del demonio tras señal de terminación. |
| `request_received` | `INFO` | `request_id` | Recepción de una solicitud por Unix Socket o TCP. |
| `request_rejected` | `WARN` | `request_id`, `job_id` (opcional) | Solicitud rechazada por error de protocolo, cola llena o cancelación inválida (`NotFound`, `AlreadyFinished`, `AlreadyCanceled`). |
| `job_queued` | `INFO` | `request_id`, `job_id` | Trabajo válido aceptado en la cola de ejecución. |
| `job_started` | `INFO` | `request_id`, `job_id` | Inicio de ejecución del proceso hijo por un worker. |
| `job_finished` | `INFO` | `request_id`, `job_id` | Finalización exitosa del proceso (`exit_code = 0`). |
| `job_error` | `WARN` / `ERROR` | `request_id`, `job_id` | Finalización anómala: `WARN` si `exit_code != 0`, o `ERROR` si terminó por señal (`exit_code > 128`). |
| `job_canceled` | `INFO` | `request_id`, `job_id` | Solicitud de cancelación aceptada (el `request_id` corresponde a la petición `cancel`). |
| `job_canceled_completed` | `INFO` | `request_id`, `job_id` | Cierre definitivo del trabajo cancelado tras recolectar el proceso hijo (conserva el `request_id` original de envío). |
| `job_escalation_sigkill` | `WARN` | `job_id` | Escalado forzoso a `SIGKILL` tras vencer `grace_ms` luego de enviar `SIGTERM`. |
| `tcp_connection_rejected` | `WARN` | `timestamp`, `level`, `event`, `message` | Conexión TCP cerrada antes de leer payload por provenir de una IP fuera de `allowed_networks` (incluye IP, conteo de intentos y aviso si activa bloqueo temporal). |
| `tcp_connection_blocked` | `WARN` | `timestamp`, `level`, `event`, `message` | Conexión TCP descartada de inmediato por provenir de una IP con bloqueo temporal activo (incluye IP y segundos restantes). |

## Ejemplo de traza correlacionada

```json
{"timestamp":"2026-11-28T22:28:27.614112299+00:00","level":"INFO","event":"request_received","request_id":"req-1","message":"Solicitud recibida"}
{"timestamp":"2026-11-28T22:28:27.625982294+00:00","level":"INFO","event":"job_queued","request_id":"req-1","job_id":7,"message":"Trabajo #7 encolado (programa: echo)"}
{"timestamp":"2026-11-28T22:28:27.637881463+00:00","level":"INFO","event":"job_started","request_id":"req-1","job_id":7,"message":"Iniciando ejecución de trabajo #7"}
{"timestamp":"2026-11-28T22:28:27.655215864+00:00","level":"INFO","event":"job_finished","request_id":"req-1","job_id":7,"message":"Trabajo #7 finalizado con exit_code=0"}
