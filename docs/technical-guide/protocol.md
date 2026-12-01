# Protocolo de comunicación de speedyG

## 1. Introducción

Este documento describe el protocolo de comunicación utilizado por speedyG para intercambiar comandos y respuestas entre los clientes y el demonio

El protocolo utiliza mensajes JSON codificados en UTF-8 y delimitados por saltos de línea (NDJSON). Los clientes envían solicitudes al demonio y reciben respuestas con el resultado de las operaciones solicitadas.

## 2. Transporte y conexión

speedyG permite la comunicación mediante los siguientes mecanismos:

### 2.1. Unix Domain Socket

La comunicación local se realiza mediante un Unix Domain Socket

- **Ruta predeterminada:** `/tmp/speedyg.sock`
- **Configuración:** puede modificarse mediante el argumento `--socket` o la variable de entorno `SPEEDYG_SOCKET`
- **Precedencia:** argumento de línea de comandos, variable de entorno y, finalmente, valor predeterminado

El cliente establece una conexión con el socket antes de enviar el comando

### 2.2. TCP (Transmission Control Protocol)

El demonio también puede habilitar la comunicación mediante TCP

- **Dirección predeterminada:** `127.0.0.1`
- **Puerto predeterminado:** `7878`
- **Estado predeterminado:** habilitado
- **Configuración:** puede modificarse mediante los argumentos `--tcp-enabled`, `--tcp-host` y `--tcp-port`, o mediante sus variables de entorno correspondientes

Cuando se configura una dirección que no es de loopback, es necesario definir una lista de direcciones IP autorizadas (`tcp_allowlist`).

El demonio verifica la dirección IP del cliente. Si no está autorizada, rechaza la conexión

Para el acceso remoto, se contempla el uso de un túnel SSH. No se recomienda exponer directamente el servicio TCP a redes no confiables.

## 3. Formato de los mensajes

### 3.1. Codificación

Los mensajes de solicitud se transmiten como objetos JSON codificados en UTF-8.

Cada solicitud debe incluir la versión del protocolo mediante el campo `version`, cuyo formato es `major.minor`. La versión actual es `1.0`.

El demonio valida que el contenido sea un objeto JSON válido y comprueba la compatibilidad de la versión antes de procesar el comando.

### 3.2. Delimitación de mensajes (framing)

El protocolo utiliza JSON delimitado por línea (NDJSON). El carácter de salto de línea (`\n`) marca el final de cada mensaje.

- Cada solicitud debe finalizar con `\n`.
- También se acepta el formato CRLF (`\r\n`).
- Si el cliente cierra su flujo de escritura sin enviar el salto de línea final, el demonio descarta la solicitud incompleta y no ejecuta ningún comando.
- Si el demonio recibe EOF sin datos, termina de procesar esa conexión sin ejecutar ninguna operación.
- Una conexión puede recibir varios mensajes, siempre que estén separados por saltos de línea.

El delimitador no forma parte del contenido JSON del mensaje.

### 3.3. Envío y recepción

El intercambio de mensajes sigue este flujo:

1. El cliente establece una conexión con el demonio mediante Unix Domain Socket o TCP.
2. El cliente construye un objeto JSON con los campos `version` y `command`.
3. El cliente codifica el objeto JSON en UTF-8 y lo envía terminado en `\n`.
4. El demonio recibe la solicitud, valida su estructura y comprueba la versión del protocolo.
5. El demonio procesa el comando y devuelve el resultado en texto plano.
6. El cliente recibe la respuesta y la muestra en la terminal.

El demonio utiliza `write_all` para transmitir las respuestas completas. La lectura de solicitudes se realiza hasta encontrar el delimitador `\n` o detectar el cierre del flujo de escritura.

### 3.4. Validación de mensajes

El demonio realiza las siguientes validaciones antes de procesar una solicitud:

- El mensaje no debe estar vacío.
- Los bytes recibidos deben representar texto UTF-8 válido.
- El contenido debe ser un objeto JSON válido.
- Debe incluir los campos `version` y `command`.
- La versión del protocolo debe ser válida y compatible con la admitida por el demonio.
- El mensaje no debe superar el tamaño máximo permitido.
- El comando no debe contener caracteres de control.
- Los argumentos deben respetar los límites de cantidad y tamaño establecidos.

Si una solicitud no cumple alguna de estas condiciones, el demonio la rechaza y devuelve el mensaje de error correspondiente.

### 3.5. Estructura de los mensajes

**Solicitudes**

Cada solicitud enviada por el cliente contiene los siguientes campos:

| Campo | Tipo | Descripción |
|---|---|---|
| `version` | String | Versión del protocolo utilizada por el cliente |
| `command` | String | Comando completo que se enviará al demonio, incluyendo sus argumentos cuando corresponda |

El demonio valida estos campos, procesa el comando y devuelve el resultado en texto plano.

Ejemplo de solicitud para enviar un trabajo:

\```json
{
  "version": "1.0",
  "command": "echo Hola mundo"
}
\```

## 4. Formato y procesamiento de comandos

### 4.1. Estructura de los comandos

Las peticiones se realizan mediante el cliente de línea de comandos `speedyg`, que establece la conexión con el demonio y envía la operación solicitada.

La estructura general es:

```text
speedyg <comando> [argumentos]
```

- `speedyg`: cliente encargado de establecer la conexión con el demonio.
- `<comando>`: operación interna o nombre de un programa externo.
- `[argumentos]`: parámetros adicionales del comando.

Ejemplos:

```bash
speedyg sleep 10
speedyg help
speedyg status
speedyg cancel 1
```

El cliente une el comando y sus argumentos en una cadena de texto, la incluye en el campo `command` de la solicitud JSON y la envía al demonio.

### 4.2. Separación de argumentos

El demonio utiliza espacios en blanco para separar el comando de sus argumentos.

- Se permiten uno o varios espacios entre elementos.
- Los espacios al inicio y al final no forman parte del comando.
- Las comillas no permiten agrupar varias palabras en un único argumento.

Por ejemplo:

```bash
speedyg echo Hola mundo
```

Se interpreta como:

- Programa: `echo`
- Argumentos: `Hola`, `mundo`

### 4.3. Comandos reservados

El demonio identifica los siguientes comandos como operaciones internas:

- `status`
- `list`
- `health`
- `cancel`
- `help`

Estos comandos tienen validaciones específicas y no se envían al ejecutor como programas externos

El comando `list` funciona como alias de `status` y no acepta argumentos

### 4.4. Ejecución de programas externos

Los comandos que no corresponden a operaciones reservadas se interpretan como programas externos y se envían al ejecutor.

Por ejemplo:

```bash
speedyg echo Hola
```

El cliente construye una solicitud con el programa `echo` y el argumento `Hola`. El demonio crea el trabajo y lo envía al scheduler

### 4.5. Restricciones de argumentos

El demonio aplica límites configurables durante el procesamiento de los comandos:

- Número máximo de argumentos: 32 por defecto
- Tamaño máximo por argumento: 256 bytes por defecto

El nombre del programa no se cuenta como argumento para el límite de cantidad de argumentos

Si se supera alguno de estos límites, el comando es rechazado y el demonio devuelve el error correspondiente

## 5. Operaciones

### 5.1. Envío de trabajos (submit)

La operación `submit` permite enviar un programa externo al demonio para crear un nuevo trabajo y agregarlo a la cola del scheduler.

**Sintaxis en la CLI:**

```bash
speedyg sleep 10
```

**Petición enviada al demonio:**

```json
{
  "version": "1.0",
  "command": "sleep 10"
}
```

**Salida mostrada al usuario:**

```text
Job #1 encolado correctamente
```

El identificador asignado permite consultar posteriormente el estado del trabajo o solicitar su cancelación.

Si la cola está llena, el demonio rechaza el nuevo trabajo y no le asigna un identificador.

**Salida mostrada al usuario por error:**

```text
Error al enviar 'sleep': la cola está llena (capacidad: 3). Espera a que se libere un espacio
```

### 5.2. Consulta de trabajos (status)

La operación `status` permite consultar los trabajos registrados en el demonio.

Tiene tres modalidades:

**a) Consultar todos los trabajos**

Muestra los trabajos pendientes, en ejecución y el historial de trabajos terminados.

**Sintaxis en la CLI:**

```bash
speedyg status
```

**Petición enviada al demonio:**

```json
{
  "version": "1.0",
  "command":"status"
}
```
**Salida mostrada al usuario cuando no existen trabajos:**

```text
No hay jobs registrados.
```

Cuando existen trabajos, el cliente muestra la información organizada en las secciones:

```text
--- Pendientes / En ejecución ---
--- Historial ---
```

Cada trabajo incluye su identificador, programa, argumentos y estado. También puede incluir el código de salida y los datos de ejecución disponibles.

**b) Consultar un trabajo por identificador**

Permite obtener información de un trabajo específico.

**Sintaxis en la CLI:**

```bash
speedyg status <id>
```

**Ejemplo:**

```bash
speedyg status 1
```

**Petición enviada al demonio:**

```json
{
  "version": "1.0",
  "command": "status 1"
}
```

**Salida mostrada al usuario:**

```text
Job #1: echo hola [Succeeded] (exit code: 0)
  ├─ Recibido:  2026-11-26 19:01:57 UTC
  ├─ Iniciado:  2026-11-26 19:01:57 UTC
  └─ Finalizado: 2026-11-26 19:01:57 UTC
  [stdout]:
    │ hola
```
Si la salida supera el límite configurado (`max_output_bytes`), se almacena únicamente hasta el máximo permitido y se muestra la marca `[salida truncada por max_output_bytes]` para indicar que el contenido está incompleto.

Si no existen trabajos con el estado solicitado, el cliente muestra:

```text
No hay jobs con el estado 'running'.
```

Si el trabajo no existe, el demonio devuelve un error

**Salida mostrada al usuario:**

```text
Error: Job #1 no encontrado
```

**c) Filtrar trabajos por estado**

Permite consultar los trabajos que se encuentran en un estado determinado.

Los estados son:

- `queued`
- `running`
- `succeeded`
- `failed`
- `canceled`
- `interrupted`

**Sintaxis en la CLI:**

```bash
speedyg status <estado>
```

**Ejemplo:**

```bash
speedyg status running
```

**Petición enviada al demonio:**

```json
{
  "version": "1.0",
  "command": "status running"
}
```

### 5.3. Listado de trabajos (list)

El comando `list` funciona como un alias de `status` y permite consultar todos los trabajos registrados en el demonio.

**Sintaxis en la CLI:**

```bash
speedyg list
```

El cliente transforma esta solicitud en la misma operación `status` utilizada para consultar todos los trabajos.

**Petición enviada al demonio:**

```json
{
  "version": "1.0",
  "command": "status"
}
```

**Salida mostrada al usuario:**

La salida tiene el mismo formato que `speedyg status`, mostrando los trabajos pendientes, en ejecución y el historial.

Si no existen trabajos registrados, muestra:

```text
No hay jobs registrados.
```

El comando `list` no acepta argumentos adicionales. Si se proporcionan, el cliente muestra un error de sintaxis.

### 5.4. Cancelación de trabajos (cancel)

La operación `cancel` permite solicitar la cancelación de un trabajo registrado en el demonio.

**Sintaxis en la CLI:**

```bash
speedyg cancel <id>
```

El identificador debe ser un número entero sin signo (`u32`).

**Ejemplo:**

```bash
speedyg cancel 1
```

**Petición enviada al demonio:**

```json
{
  "version": "1.0",
  "command": "cancel 1"
}
```

**Resultados posibles:**

**a) Cancelación exitosa**

**Salida mostrada al usuario:**

```text
Job #1 cancelado correctamente
```

**b) El trabajo ya estaba cancelado**

**Salida mostrada al usuario:**

```text
Job #1 ya estaba cancelado; no se realizó una nueva cancelación
```

**c) El trabajo ya terminó**

**Salida mostrada al usuario:**

```text
Error: No se puede cancelar el Job #1: ya está terminado (estado: Succeeded). Consulta 'status 1' para ver su resultado
```

**d) El trabajo no existe**

**Respuesta de error del demonio:**

**Salida mostrada al usuario:**

```text
Error: No se puede cancelar el Job #1: no encontrado (no existe un trabajo con ese ID). Usa 'status' para ver los IDs disponibles
```

**e) Identificador inválido**

Si el identificador no es un número entero válido, el cliente muestra:

```text
Error de sintaxis: El ID debe ser un entero
```

**f) Falta el identificador**

Si no se proporciona el identificador, el cliente muestra:

```text
Error de sintaxis: cancel requiere un ID
```

Cuando se cancela un trabajo que estaba ejecutándose, el demonio solicita la terminación de su grupo de procesos mediante el mecanismo de cancelación. Si estaba en espera, lo retira de la cola.

Después de una cancelación exitosa, el demonio intenta despachar otro trabajo pendiente si existe capacidad disponible.

### 5.5. Estado del servidor (health)

La operación `health` permite consultar el estado actual del demonio y algunos datos de su funcionamiento.

**Sintaxis en la CLI:**

```bash
speedyg health
```

No recibe argumentos.

**Petición enviada al demonio:**

```json
{
  "version": "1.0",
  "command": "health"
}
```

**Respuesta del demonio:**

**Salida mostrada al usuario:**

```text
status=active
service_version=1.0.0-rc1
uptime_seconds=3600
running=2
queued=1
queue_capacity=3
recent_errors=[{"evento:"job_error","job_id":125,"level": "WARN", "message": "Trabajo finalizado con error (exit_code=127)....}]
recent_errors_status=available
```

**Descripción de los campos:**

- `status`: indica el estado del servicio.
- `service_version`: versión del servicio.
- `uptime_seconds`: tiempo transcurrido desde que inició el demonio, expresado en segundos.
- `running`: cantidad de trabajos en ejecución.
- `queued`: cantidad de trabajos en espera.
- `queue_capacity`: capacidad máxima de la cola de espera.
- `recent_errors` : los tres ultimos errores.
- `recent_errors_status`: si hubo o no errores

### 5.6. Comandos speedyG disponibles (help)

La operación `help` permite consultar la lista de comandos speedyG disponibles.

**Sintaxis en la CLI:**

```bash
speedyg help
```

No recibe argumentos.

**Petición enviada al demonio:**

```json
{
  "version": "1.0",
  "command": "help"
}
```

**Respuesta del demonio:**

**Salida mostrada al usuario:**

```text
Comandos speedyG disponibles: health, help, list, status [id], cancel <id>
```

### 6. Manejo de errores

El demonio identifica los errores que pueden producirse durante la recepción, validación y procesamiento de las peticiones

Cuando ocurre un error durante el procesamiento de una petición, el demonio devuelve un mensaje de error que el cliente muestra en la terminal.

Los mensajes mostrados al usuario en la CLI mantienen un formato legible

#### 6.1. Errores de sintaxis y argumentos

Se producen cuando una petición contiene argumentos incorrectos o no cumple con las reglas de la operación solicitada.

**Ejemplos:**

| Petición en la CLI | Mensaje mostrado al usuario |
|---|---|
| `speedyg health extra` | `Error de sintaxis: health no recibe argumentos` |
| `speedyg cancel` | `Error de sintaxis: cancel requiere un ID` |
| `speedyg cancel abc` | `Error de sintaxis: El ID debe ser un entero` |
| `speedyg status 1 2` | `Error de sintaxis: status solo acepta un argumento opcional (ID o estado)` |
| `speedyg list extra` | `Error de sintaxis: list no recibe argumentos` |
| `speedyg status abc` | `Error de sintaxis: El argumento de status debe ser un ID entero o un estado válido (queued, running, succeeded, failed, canceled, interrupted)` |
| `speedyg help extra` | `Error de sintaxis: help no recibe argumentos` |

#### 6.2. Errores por límites del mensaje y argumentos

El demonio valida el tamaño de los mensajes recibidos y limita la cantidad de argumentos y el tamaño individual de cada uno.

**Ejemplos:**

| Condición | Mensaje mostrado al usuario |
|---|---|
| Mensaje que supera el tamaño máximo permitido | `Error: el mensaje supera el tamanio maximo permitido.` |
| Mensaje con codificación UTF-8 inválida | `Error: mensaje rechazado por formato UTF-8 invalido. Envia texto valido.` |
| Comando que supera el máximo de argumentos | `Error de sintaxis: El comando supera el máximo de 32 argumentos` |
| Argumento que supera el tamaño máximo permitido | `Error de sintaxis: El argumento '...' supera el máximo de 256 bytes` |

Los límites predeterminados son:

- Tamaño máximo del mensaje: 65 536 bytes
- Cantidad máxima de argumentos: 32
- Tamaño máximo por argumento: 256 bytes

#### 6.3. Errores relacionados con los trabajos

Se producen cuando un trabajo no existe, ya terminó o no puede agregarse a la cola.

**Ejemplos:**

| Condición | Mensaje mostrado al usuario |
|---|---|
| La cola está llena | `Error al enviar 'sleep': la cola está llena (capacidad: 3). Espera a que se libere un espacio` |
| Se consulta un ID inexistente | `Error: Job #1 no encontrado` |
| Se intenta cancelar un trabajo inexistente | `Error: No se puede cancelar el Job #1: no encontrado (no existe un trabajo con ese ID). Usa 'status' para ver los IDs disponibles` |
| Se intenta cancelar un trabajo que ya terminó | `Error: No se puede cancelar el Job #1: ya está terminado (estado: Succeeded). Consulta 'status 1' para ver su resultado` |
| Se consulta la salida de un trabajo que aún no tiene datos | `Error: El trabajo #1 aún no tiene salida disponible (estado: queued)` |

La capacidad de la cola corresponde únicamente a los trabajos en espera; no incluye los trabajos que están en ejecución.

#### 6.4. Errores de conexión y acceso

Se producen cuando un cliente no puede establecer comunicación con el demonio o cuando el servicio no puede aceptar nuevas peticiones.

**Comportamiento:**

| Condición | Respuesta o comportamiento |
|---|---|
| Cliente TCP cuya IP no está autorizada | El demonio cierra la conexión sin enviar una respuesta |
| El demonio se está apagando y recibe una nueva conexión | `Error: El demonio se esta apagando, no se aceptan nuevos comandos.` |
| El cliente intenta conectarse cuando el demonio no está ejecutándose | El cliente muestra un mensaje indicando que el demonio no está en ejecución y termina con código de salida 3 |

La autorización de clientes TCP se realiza mediante una lista de direcciones IP permitidas (`tcp_allowlist`).

#### 6.5. Desconexiones y errores de comunicación

El protocolo contempla los siguientes comportamientos ante interrupciones de la comunicación:

- **Cliente desconectado antes de enviar un mensaje:** si el demonio recibe EOF sin datos, termina de procesar esa conexión sin ejecutar ningún comando.
- **Cliente desconectado después de enviar un mensaje completo:** si el mensaje termina con `\n` y es válido, el demonio lo procesa.
- **Mensaje incompleto terminado por EOF:** si el cliente cierra la conexión sin enviar el salto de línea final, el demonio descarta la solicitud y no ejecuta ningún comando.
- **Error durante la escritura de la respuesta:** el demonio registra el error y termina el procesamiento de esa conexión.

#### 6.6. Lecturas y escrituras parciales

La comunicación utiliza operaciones de lectura y escritura asíncronas para intercambiar mensajes entre el cliente y el demonio.

- **Lecturas parciales:** el demonio acumula los datos recibidos hasta encontrar un salto de línea (`\n`) o hasta que se cierre el flujo de escritura del cliente (EOF).
- **Escrituras:** el cliente y el demonio utilizan `write_all`, que continúa escribiendo los datos hasta completar el envío o producir un error.
- **Delimitación:** cada solicitud se procesa únicamente cuando se recibe su delimitador (`\n`). Si se alcanza EOF sin recibirlo, la solicitud se descarta.

## 7. Versionado del protocolo

El protocolo utiliza un esquema de versionado `major.minor` para identificar la versión de las reglas de comunicación entre el cliente y el demonio.

La versión del protocolo es independiente de la versión del servicio:

- **Versión del servicio:** identifica la versión del programa speedyG.
- **Versión del protocolo:** identifica la versión de las reglas utilizadas para intercambiar mensajes.

La versión actual del protocolo es `1.0`.

Cada solicitud enviada por el cliente debe incluir la versión del protocolo mediante el campo `version` del mensaje JSON.

El demonio comprueba la versión recibida para determinar si es compatible con la que utiliza. Las respuestas se devuelven en texto plano y no incluyen un campo de versión.

Este mecanismo no requiere un handshake ni una negociación previa entre el cliente y el demonio.
### 7.1. Compatibilidad de versiones

El demonio comprueba la versión recibida en cada solicitud.

- Rechaza versiones cuyo número mayor sea diferente al que utiliza.
- Rechaza versiones cuyo número menor sea superior al que soporta.
- Acepta versiones con el mismo número mayor y un número menor igual o inferior al actual.

Actualmente, el demonio utiliza la versión `1.0`.

### 8. Límites y capacidades

El servicio establece los siguientes límites para controlar el procesamiento de peticiones y la ejecución de trabajos.

| Parámetro | Valor predeterminado | Descripción |
|---|---:|---|
| Tamaño máximo del mensaje | 65 536 bytes | Tamaño máximo permitido por mensaje recibido |
| Cantidad máxima de argumentos | 32 | Número máximo de argumentos por comando, sin contar el nombre del programa |
| Tamaño máximo por argumento | 256 bytes | Cantidad máxima de bytes permitidos por argumento |
| Capacidad de la cola | 3 trabajos | Cantidad máxima de trabajos en espera |
| Trabajos simultáneos | 3 trabajos | Cantidad máxima de trabajos que pueden ejecutarse al mismo tiempo |
| Conexiones simultáneas | 10 clientes | Cantidad máxima de conexiones de clientes activas |

Los límites pueden modificarse mediante los argumentos de configuración o las variables de entorno correspondientes, cuando exista una opción de configuración para ello.

**Conexiones de clientes:**

El demonio acepta conexiones mediante Unix Domain Socket y TCP. Se permite un máximo de 10 conexiones simultáneas. Las conexiones adicionales serán rechazadas.

### 8.1. Control de acceso por origen y bloqueo temporal (TCP)

Cuando el listener TCP acepta una conexión (`accept()`), `TcpAccessGuard` evalúa la dirección IP de origen **antes de leer cualquier byte del stream**:

1. **Verificación de bloqueo activo:** Si la IP tiene una ventana `blocked_until` vigente (`now < blocked_until`), la conexión se cierra de inmediato (`drop(stream)`), se emite el evento `tcp_connection_blocked` y no se procesa ningún mensaje. Si la ventana ya expiró, se limpian `blocked_until` y el contador `rejected_count`.
2. **Validación de red autorizada:** Si `allowed_networks` está vacía, solo se autorizan direcciones `loopback`. Si contiene entradas CIDR, la IP debe pertenecer al menos a una subred configurada.
3. **Acumulación y bloqueo:** Si la IP no está autorizada, se incrementa su `rejected_count`, se emite `tcp_connection_rejected` (registrando IP, marca temporal y motivo sin leer el payload) y se cierra el socket. Al alcanzar `max_rejected_attempts` (por defecto `5`), se activa un bloqueo temporal por `block_duration_secs` (por defecto `60` segundos).