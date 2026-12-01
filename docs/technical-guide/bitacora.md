# Bitácora estructurada de eventos (`events.jsonl`)

El demonio `speedyG` registra de forma persistente los eventos operativos y transiciones de ciclo de vida en el archivo `<data_dir>/events.jsonl` (por defecto `/tmp/speedyg-data/events.jsonl`).

## Formato JSONL y persistencia

- **Formato:** JSON Lines (**JSONL**), donde cada línea es un objeto JSON independiente codificado en UTF-8 y terminado en `\n`.
- **Sincronización:** Cada evento se escribe en modo *append* y ejecuta `flush` inmediato a disco para evitar pérdida de registros ante caídas o reinicios abruptos del servicio.
- **Correlación (`RNF-22`):** Toda solicitud entrante recibe un identificador único (`req-<n>`). Cuando la solicitud encola un trabajo, ese mismo `request_id` se asocia al trabajo y se propaga en todos sus eventos posteriores (`job_queued`, `job_started`, `job_finished`, `job_error` y `job_canceled_completed`).
- **Origen y sanitización (`RNF-15` / `RNF-22`):** Además de `request_id` y `job_id`, los eventos derivados de conexiones de red o ejecución de trabajos propagan el campo `client_ip` (IP del cliente en TCP o `"unix"` en socket local). Antes de persistirse, el campo `message` pasa por `sanitize_message` para redactar valores sensibles (`SPEEDYG_*`, tokens, contraseñas o credenciales `Bearer`) como `[REDACTED]`.

## Esquema de campos

| Campo | Tipo | Obligatorio | Descripción |
| :--- | :--- | :--- | :--- |
| `timestamp` | `string` (RFC 3339 UTC) | Sí | Fecha y hora exacta en UTC en que se emitió el evento. |
| `level` | `string` | Sí | Nivel de severidad del evento: `INFO`, `WARN` o `ERROR`. |
| `event` | `string` | Sí | Nombre identificador del evento ocurrido. |
| `request_id` | `string` | Condicional | Identificador de correlación (`req-<n>`) presente en todos los eventos derivados de una solicitud o trabajo. |
| `job_id` | `number` | Condicional | Identificador numérico del trabajo afectado (presente en eventos de ciclo de vida de trabajos). |
| `message` | `string` | Sí | Mensaje descriptivo con el contexto del evento (`exit_code`, motivo de rechazo, señal enviada, etc.). |
| `client_ip` | `string` | Condicional | Origen de la conexión del cliente: dirección IP remota en conexiones TCP (p. ej. `127.0.0.1`) o `"unix"` cuando proviene del *Unix Domain Socket* local. |

## Catálogo de eventos

| Evento | Nivel | Campos asociados | Descripción |
| :--- | :--- | :--- | :--- |
| `service_started` | `INFO` | `timestamp`, `level`, `event`, `message` | Arranque inicial del demonio `speedyG`. |
| `service_stopped` | `INFO` | `timestamp`, `level`, `event`, `message` | Apagado controlado del demonio tras señal de terminación. |
| `request_received` | `INFO` | `request_id`, `client_ip` | Recepción de una solicitud por Unix Socket o TCP. |
| `request_rejected` | `WARN` | `request_id`, `client_ip`, `job_id` (opcional) | Solicitud rechazada por error de protocolo o cancelación inválida (`NotFound`, `AlreadyFinished`, `AlreadyCanceled`). |
| `job_queued` | `INFO` | `request_id`, `client_ip`, `job_id` | Trabajo válido aceptado en la cola de ejecución. |
| `job_rejected` | `WARN` | `request_id`, `client_ip` | Solicitud de envío rechazada explícitamente porque la cola alcanzó su capacidad máxima (`SPEEDYG_QUEUE_CAP`). |
| `job_started` | `INFO` | `request_id`, `client_ip`, `job_id` | Inicio de ejecución del proceso hijo por un worker. |
| `job_finished` | `INFO` | `request_id`, `client_ip`, `job_id` | Finalización exitosa del proceso (`exit_code = 0`). |
| `job_error` | `WARN`/`ERROR` | `request_id`, `client_ip`, `job_id` | Finalización anómala: `WARN` si `exit_code != 0`, o `ERROR` si terminó por señal (`exit_code > 128`). |
| `job_canceled` | `INFO` | `request_id`, `client_ip`, `job_id` | Solicitud de cancelación aceptada (el `request_id` corresponde a la petición `cancel`). |
| `job_canceled_completed` | `INFO` | `request_id`, `client_ip`, `job_id` | Cierre definitivo del trabajo cancelado tras recolectar el proceso hijo (conserva el `request_id` original de envío). |
| `job_escalation_sigkill` | `WARN` | `request_id`, `client_ip`, `job_id` | Escalado forzoso a `SIGKILL` tras vencer `grace_ms` luego de enviar `SIGTERM`. |
| `tcp_connection_rejected` | `WARN` | `client_ip`, `message` | Conexión TCP cerrada antes de leer payload por provenir de una IP fuera de `allowed_networks` o superar límite de clientes. |
| `tcp_connection_blocked` | `WARN` | `client_ip`, `message` | Conexión TCP descartada de inmediato por provenir de una IP con bloqueo temporal activo. |
| `client_disconnected` | `INFO`/`WARN` | `client_ip`, `request_id` (opcional) | El cliente cerró la conexión (`INFO` en fin de flujo limpio) o se interrumpió la lectura/escritura (`WARN`). |

## Ejemplo de traza correlacionada
```json
{"timestamp":"2026-12-01T06:55:23.627754702+00:00","level":"INFO","event":"request_received","request_id":"req-1","client_ip":"127.0.0.1","message":"Solicitud recibida"}
{"timestamp":"2026-12-01T06:55:23.638232066+00:00","level":"INFO","event":"job_queued","request_id":"req-1","client_ip":"127.0.0.1","job_id":15,"message":"Trabajo #15 encolado (programa: sleep)"}
{"timestamp":"2026-12-01T06:55:23.664475159+00:00","level":"INFO","event":"job_started","request_id":"req-1","client_ip":"127.0.0.1","job_id":15,"message":"Iniciando ejecución de trabajo #15"}
{"timestamp":"2026-12-01T06:55:24.669303288+00:00","level":"INFO","event":"client_disconnected","client_ip":"127.0.0.1","message":"Cliente desconectado (fin de flujo)"}
{"timestamp":"2026-12-01T06:55:25.693546919+00:00","level":"INFO","event":"job_finished","request_id":"req-1","client_ip":"127.0.0.1","job_id":15,"message":"Trabajo #15 finalizado con exit_code=0"}
```

## Sanitización de secretos (`RNF-15`)
Para evitar la exposición de credenciales o parámetros internos en `events.jsonl`, `EventLogger` filtra automáticamente cada `message` antes de serializarlo:

- **Variables de entorno del demonio:** Cualquier asignación con prefijo `SPEEDYG_` (p. ej. `SPEEDYG_TOKEN=...`) se redacta como `SPEEDYG_<NOMBRE>=[REDACTED]`.
- **Claves y tokens genéricos:** Pares `clave=valor` o `clave:valor` cuyos nombres contengan `SECRET`, `TOKEN`, `PASSWORD`, `PASSWD`, `API_KEY`, `APIKEY`, `PRIVATE_KEY`, `AUTH` o `CREDENTIAL` se reemplazan por `<CLAVE>=[REDACTED]`.
- **Credenciales `Bearer`:** Cualquier token precedido por `Bearer ` se sustituye por `Bearer [REDACTED]`.
