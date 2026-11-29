# Consulta de la bitácora de eventos (`events.jsonl`)

El servicio `speedyG` registra toda su actividad operativa en el archivo `<data_dir>/events.jsonl` (por defecto `/tmp/speedyg-data/events.jsonl`). Cada línea del archivo es un objeto JSON independiente (**JSONL**), lo que permite inspeccionarlo con herramientas estándar de terminal como `grep` y `jq`.

## Estructura básica de cada registro

Cada línea contiene:

- `timestamp`: fecha y hora UTC del evento.
- `level`: severidad (`INFO`, `WARN` o `ERROR`).
- `event`: tipo de evento (`job_queued`, `job_started`, `job_finished`, `job_error`, `job_canceled`, `job_canceled_completed`, `request_rejected`, etc.).
- `request_id`: identificador único de la solicitud (`req-<n>`) para seguir toda la traza de principio a fin.
- `job_id`: identificador numérico del trabajo (cuando aplica).
- `message`: descripción legible del resultado o motivo.

## Consultas con `grep`

```bash
# Ver los últimos 20 eventos registrados
tail -n 20 /tmp/speedyg-data/events.jsonl

# Rastrear todos los eventos asociados a un trabajo específico (ej. job_id = 7)
grep '"job_id":7' /tmp/speedyg-data/events.jsonl

# Seguir la traza completa de una solicitud por su request_id
grep '"request_id":"req-1"' /tmp/speedyg-data/events.jsonl

# Filtrar únicamente advertencias y errores operativos
grep -E '"level":"(WARN|ERROR)"' /tmp/speedyg-data/events.jsonl

##Consultas estructuradas con ‘jq’

 # Formatear todas las líneas JSONL para lectura cómoda
jq . /tmp/speedyg-data/events.jsonl

# Listar solo hora, nivel, evento y mensaje de cada registro
jq -r '[.timestamp, .level, .event, .message] | @tsv' /tmp/speedyg-data/events.jsonl

# Filtrar todos los eventos de un trabajo específico (ej. job_id == 7)
jq 'select(.job_id == 7)' /tmp/speedyg-data/events.jsonl

# Consultar solicitudes rechazadas o trabajos con error
jq 'select(.level == "WARN" or .level == "ERROR")' /tmp/speedyg-data/events.jsonl

EOF 

