# Guía de usuario

speedyG es un servicio (*daemon*) para Linux que ejecuta comandos como **trabajos**: los pones en una cola, los consultas, los listas y, si hace falta, los cancelas. Esta guía te lleva de cero a tu primer trabajo sin ayuda del equipo.

## 1. Requisitos

- Debian (probado en Debian 13, kernel 6.12) o distribución Linux equivalente.
- Rust y Cargo (instalados con `rustup`).
- Git.
- No necesitas permisos de administrador para ejecutar SpeedyG. La instalación de dependencias del sistema sí requiere permisos de administrador.

## 2. Instalación

```bash
# Herramientas de compilación
sudo apt update
sudo apt install -y build-essential git curl pkg-config

# Solo si la compilación se queja de SQLite:
sudo apt install -y libsqlite3-dev

# Rust
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
source "$HOME/.cargo/env"

# Código y compilación
git clone https://github.com/Eric-k-Lataa/speedyG.git
cd speedyG
cargo build
cargo test
```
### Instalación de los ejecutables

Desde el directorio del repositorio, instala los ejecutables para poder utilizar `speedyG` y `speedyg` directamente, sin anteponer `cargo run`:

```bash
cargo install --path . 
```
Los ejecutables quedan instalados en ~/.cargo/bin. Asegúrate de que este directorio esté incluido en tu variable PATH.

Con cargo build:

```bash
cargo build 
```
Se generan dos programas en `target/debug/`:

| Programa | Qué es |
| --- | --- |
| `speedyG` | El servicio (daemon), encargado de gestionar y ejecutar los trabajos |
| `speedyg` | El cliente CLI, utilizado para enviar comandos al servicio |

> Ojo con las mayúsculas: `speedyG` (servicio) y `speedyg` (cliente) son programas distintos.


## 3. Iniciar el servicio

En una terminal:

    speedyG

Debes ver una línea parecida a: `Demonio speedyG escuchando en /tmp/speedyg.sock`. **Deja esa terminal abierta**; para detener el servicio presiona `Ctrl+C`.

Comprueba que responde (en otra terminal):

    speedyg health

Resultado esperado: una respuesta de varias líneas con el resumen de salud del servicio; la primera línea es `status=active`:

    status=active
    service_version=<versión>
    uptime_seconds=<segundos desde el arranque>
    running=<trabajos en ejecución>
    queued=<trabajos en cola>
    queue_capacity=<capacidad máxima de la cola>
    recent_errors=<ultimos 3 errores>
    recent_errors_status=<errores encontrados>

Para consultar los comandos disponibles:

    speedyg help

### Conexión desde otro equipo

speedyG también permite conexiones mediante TCP para que otros equipos de una red privada o VPN puedan utilizar el servicio.

Por defecto, TCP está habilitado, pero escucha en `127.0.0.1`, por lo que solamente acepta conexiones locales. Para permitir conexiones desde otros equipos, el administrador debe configurar:

- `tcp_enabled`: habilita el servicio TCP.
- `tcp_host`: dirección IP de escucha. Por defecto, `127.0.0.1`.
- `tcp_port`: puerto de escucha. Por defecto, `7878`.
- `tcp_allowlist`: direcciones IP autorizadas para conexiones no locales.

Cuando `tcp_host` utiliza una dirección distinta de `127.0.0.1`, es obligatorio configurar `tcp_allowlist` con las direcciones IP autorizadas.

Por ejemplo, para permitir conexiones desde otros equipos, configura las siguientes variables en el equipo donde se ejecuta el servicio:

    export SPEEDYG_TCP_ENABLED=true
    export SPEEDYG_TCP_HOST=0.0.0.0
    export SPEEDYG_TCP_PORT=7878
    export SPEEDYG_TCP_ALLOWLIST=192.168.1.20,192.168.1.21

    speedyG

Sustituye las direcciones IP de ejemplo por las de los equipos autorizados. La dirección `0.0.0.0` permite escuchar en todas las interfaces de red, pero las conexiones siguen restringidas por `tcp_allowlist`.

El equipo cliente debe encontrarse en la red permitida y utilizar la dirección IP y el puerto configurados en el servicio.

Se recomienda no exponer el servicio directamente a Internet.

#### Uso del cliente CLI en modo remoto (TCP)

Para ejecutar operaciones desde otro equipo, pasa las opciones de conexión **antes** del comando (`--host` y `--port`), o define las variables de entorno `SPEEDYG_HOST` y `SPEEDYG_PORT`:

    # Enviar un trabajo remoto
    speedyg --host 192.168.1.10 --port 7878 echo hola

    # Consultar estado
    speedyg --host 192.168.1.10 --port 7878 status 7

    # Filtrar trabajos por estado
    speedyg --host 192.168.1.10 --port 7878 status running

    # Recuperar stdout y stderr por separado
    speedyg --host 192.168.1.10 --port 7878 output 7 stdout
    speedyg --host 192.168.1.10 --port 7878 output 7 stderr

    # Cancelar un trabajo remoto
    speedyg --host 192.168.1.10 --port 7878 cancel 7

También puedes configurar la dirección del servidor una sola vez para la sesión actual:

    export SPEEDYG_HOST=192.168.1.10
    export SPEEDYG_PORT=7878

Las respuestas y los mensajes de error son equivalentes a los obtenidos en modo local mediante socket Unix.

## 4. Enviar un trabajo

```bash
speedyg echo hola
```

Respuesta esperada: `Job #7 encolado correctamente`. El número es el **ID del trabajo**: anótalo, lo necesitas para consultarlo o cancelarlo.

Trabajo de varios segundos, para practicar:

```bash
speedyg sleep 30
```

## 5. Consultar el estado

```bash
speedyg status 7
```

Ejemplos de respuesta:

```text
Job #8: sleep 10 [Running]
Job #8: sleep 10 [Succeeded] (exit code: 0)
```

La consulta muestra el estado del trabajo y, cuando está disponible, su código de salida y resultado de ejecución. La salida almacenada tiene un límite de 1.000.000 de bytes por trabajo. Si se supera, el contenido excedente se descarta y se indica que la salida fue truncada.

## 6. Listar trabajos

```bash
speedyg list
```

Muestra el ID y el estado de cada trabajo registrado.

### Consultar la salida de un trabajo (`output`)

Para recuperar explícitamente `stdout` y `stderr` de un trabajo:

```bash
# Ver ambos flujos separados (=== STDOUT === y === STDERR ===)
speedyg output 7

# Ver únicamente stdout o stderr
speedyg output 7 stdout
speedyg output 7 stderr
```

Si el trabajo aún está en cola (`queued`) o ejecutándose (`running`) sin haber generado salida, el servicio responde indicando que todavía no hay salida disponible.

## 7. Cancelar un trabajo

```bash
speedyg cancel 8 
```

- Si el trabajo está **en cola**, se marca como cancelado, y aunque termine, el resultado es ignorado.
- Si dos personas cancelan a la vez, ambas reciben una respuesta clara y el trabajo queda en un único estado final. No se puede cancelar algo ya cancelado por otra terminal.

### Estados posibles

| Estado | Significado |
| --- | --- |
| `Queued` | Aceptado y esperando su turno |
| `Running` | Ejecutándose |
| `Succeeded` | Terminó con código de salida 0 |
| `Failed` | Terminó con error (código distinto de 0 o por señal) |
| `Canceled` | Fue cancelado |
| `Interrupted` | El servicio se reinició mientras el trabajo estaba en ejecución, por lo que ya no se controla |

Los estados `Succeeded`, `Failed`, `Canceled` e `Interrupted` son **finales**: no cambian.

## 8. Mensajes y su significado

### 8.1 Catálogo

| Situación | Mensaje (orientativo) | Significado | Qué hacer |
| --- | --- | --- | --- |
| Trabajo aceptado | `Job #N encolado correctamente` | El trabajo quedó registrado con ese ID | Guarda el ID |
| Servicio activo | `status=active` (seguido de versión, uptime, trabajos en ejecución, en cola y capacidad de la cola) | El servicio responde | Nada |
| Estado de un trabajo | `Job #N: <comando> [<Estado>]` | Estado actual | Nada |
| Comando vacío o mal formado | rechazo con la causa | La solicitud no es válida | Revisa la sintaxis |
| No se puede conectar | error de conexión al socket | El servicio no está corriendo, o el socket no existe | Inicia el servicio (sección 3) |
| Job inexistente | mensaje de "no existe" | Job no encontrado | Revisa el ID con `status` |
| Cancelar un job ya terminado | mensaje de "ya terminó" | No hay nada que cancelar | Consulta su estado |
| Trabajo sin salida todavía | `Error: El trabajo #N aún no tiene salida disponible (estado: <estado>)` | El trabajo está en cola o iniciando y no tiene salida aún | Espera a que avance y vuelve a ejecutar `output` |
| Conexión remota rechazada | `Error de conexión: El servidor cerró la conexión sin responder. Acción sugerida: verifique que su IP esté autorizada en tcp_allowlist.` | La IP del cliente no está autorizada en el servidor TCP | Pide al administrador agregar tu IP a `tcp_allowlist` |

## 9. Consultar la bitácora de eventos

speedyG registra eventos operativos y errores en una bitácora estructurada en formato JSONL (un registro JSON por línea).

La ubicación predeterminada es:

```bash
/tmp/speedyg-data/events.jsonl
```
El archivo se crea automáticamente dentro del directorio configurado mediante data_dir.

Para consultar su contenido:
```bash
cat /tmp/speedyg-data/events.jsonl
```

## 10. Problemas frecuentes

| Problema | Causa probable | Solución |
| --- | --- | --- |
| `Address already in use` o el servicio no arranca | Puede existir otra instancia del servicio o un socket residual | Comprueba si hay otro servicio (`pgrep -a speedyG`). Si no está ejecutándose, elimina el socket residual (`rm /tmp/speedyg.sock`) e intenta iniciar nuevamente |
| El cliente no conecta | Servicio detenido | Inicia el servicio |
| Un trabajo se queda en `Queued` | Se alcanzó el límite de concurrencia | Espera a que termine alguno o súbe en la configuración |
| Un trabajo no entra ni en `Queued` | Se alcanzó el límite de cola | Espera a que se libere alguno o súbe en la configuración |
| El comando `speedyg` no se reconoce | Los ejecutables no están instalados o `~/.cargo/bin` no está en `PATH` | Ejecuta `cargo install --path .` desde el repositorio y verifica la variable `PATH` |

## 11. Cerrar y recuperar el servicio

Para detener el servicio de forma controlada, presiona `Ctrl+C` en la terminal donde se está ejecutando.

- Los trabajos en ejecución reciben una solicitud de cancelación.
- Los trabajos en cola pueden comenzar si se libera capacidad antes de que termine el servicio.
- Si el servicio se cierra mientras todavía hay trabajos en ejecución, estos se recuperan como `Interrupted` al iniciar nuevamente.
- Los trabajos que permanecían en cola se conservan para continuar su ejecución después de la recuperación.

Si la terminal se cierra inesperadamente, los trabajos que estaban en ejecución se recuperan como `Interrupted`, mientras que los que estaban en cola se conservan.

Para recuperar el servicio, vuelve a iniciarlo:

```bash
speedyG
```

## 12. Prueba con una persona ajena (RNF-23)

Para cerrar el issue #83 hace falta que alguien ajeno al equipo siga **solo esta guía**. Anota aquí el resultado:

| Campo | Valor |
| --- | --- |
| Persona | Alberto Mancillas M |
| Fecha | 30-10-2026 |
| ¿Instaló, inició, envió y consultó un trabajo sin ayuda? | Sí |
| Pasos donde se atoró | Algunas ocasiones olvido colocar el comando completo para enviar ordenes al Daemon o problemas con la g|
| Correcciones aplicadas | Marcar la diferencia entre g y G. |


## 12. Control de acceso TCP y bloqueo temporal (A3-09)

Por seguridad, el listener TCP de `speedyG` restringe el origen de las conexiones remotas mediante una lista de redes autorizadas (`allowed_networks` / `--tcp-allowlist`) en formato IP o CIDR (IPv4 e IPv6):

- **Sin `allowed_networks` configurada:** el servicio acepta únicamente conexiones provenientes de `localhost` (`127.0.0.1` / `::1`).
- **Validación estricta al arrancar:** el demonio rechaza iniciar si se incluyen rangos públicos en `allowed_networks` (p. ej. `8.8.8.8/32` o `0.0.0.0/0`) o si se configura una interfaz no-loopback (`0.0.0.0` o IP LAN/VPN) sin una `allow-list` válida.
- **Cierre inmediato:** cualquier conexión TCP desde una IP fuera de las subredes permitidas se cierra de inmediato antes de leer datos y se registra en `events.jsonl` sin volcar su contenido.

### Política de bloqueo temporal

Para mitigar intentos repetidos desde orígenes no autorizados:

- **Umbral de rechazos (`max_rejected_attempts` / `SPEEDYG_MAX_REJECTED_ATTEMPTS`):** tras **5** intentos consecutivos rechazados desde una misma IP (valor por defecto), el servicio bloquea temporalmente dicha dirección.
- **Duración del bloqueo (`block_duration_secs` / `SPEEDYG_BLOCK_DURATION_SECS`):** durante **60 segundos** (valor por defecto), cualquier nueva conexión desde la IP bloqueada se descarta de inmediato (`tcp_connection_blocked`).
- **Restablecimiento:** una vez transcurrida la ventana de bloqueo, el contador de intentos rechazados de esa IP se reinicia a cero en su siguiente conexión.
