# Modelo de amenazas básico y mínimo privilegio (A3-15)

Requisitos: RNF-16 (mínimo privilegio y modelo de amenazas), RNF-34 (análisis de riesgo de decisiones de seguridad), con apoyo en RNF-03, RNF-12, RNF-13 y RNF-15.

| Campo | Valor |
| --- | --- |
| Issue | #125 (A3-15) |
| Versión analizada | `1.0.0-rc1`, rama `erick` |
| Autor | Erick Saúl Padilla Franco |
| Revisión por otro integrante | **Pendiente** |
| Última actualización | 2026-12-01 |

## 1. Alcance y método

Este documento cubre el daemon `speedyG` y el cliente `speedyg` tal como están en el repositorio. Complementa la tabla breve de [`arquitectura.md` §9](arquitectura.md) y de [`README.md` §9](README.md), que quedan como resumen.

El análisis se hizo **por inspección del código y de los casos de verificación existentes**. No es una prueba de penetración. Cada afirmación indica cómo se sustenta:

- **TC-xxx (run-id):** hay un caso de verificación con resultado registrado.
- **Inspección:** se leyó el código, pero ningún TC lo prueba. Debe leerse como hipótesis fundada, no como hecho comprobado.
- **Sin evidencia:** no hay ni TC ni inspección completa.

Fuera de alcance: seguridad del sistema operativo, de la red, de la VPN y de los programas que los usuarios deciden ejecutar.

## 2. Activos

| ID | Activo | Por qué importa | Dónde está |
| --- | --- | --- | --- |
| AS-01 | Capacidad de ejecutar comandos como el usuario del daemon | Es la función del servicio; quien la controla controla la cuenta del daemon | `Executor::spawn_cmd` (`sh -c`) en [`src/executor.rs`](../../src/executor.rs) |
| AS-02 | Disponibilidad del servicio | Cola, concurrencia y conexiones son finitas | Scheduler y listeners en [`src/main.rs`](../../src/main.rs) |
| AS-03 | Comandos y salidas de los trabajos | Pueden contener datos sensibles que el usuario puso en argumentos o que el programa imprime | Memoria, `speedyg.db`, `scheduler.json` |
| AS-04 | Bitácora y logs del daemon | Evidencia de operación y de rechazos; no deben filtrar secretos | `events.jsonl`, salida de `tracing` (`daemon.log` en las corridas) |
| AS-05 | Integridad del estado persistido | Un estado alterado cambia qué se recupera tras reiniciar | `speedyg.db`, `scheduler.json` |
| AS-06 | Cuenta y máquina que ejecutan el daemon | Todo lo que un trabajo hace, lo hace con esos privilegios | Sistema operativo |

## 3. Actores

| ID | Actor | Capacidad supuesta | Confianza |
| --- | --- | --- | --- |
| AC-01 | Operador | Arranca el daemon, elige configuración y usuario | Total |
| AC-02 | Cliente local legítimo | Puede conectarse al socket Unix | Alta (por permisos del sistema de archivos) |
| AC-03 | Cliente remoto autorizado | IP dentro de `tcp_allowlist` | Media: la IP no es una identidad |
| AC-04 | Usuario local no autorizado | Cuenta distinta en la misma máquina; puede leer `/tmp` | Nula |
| AC-05 | Host de red no autorizado | Alcanza el puerto TCP pero no está en la allow-list | Nula |
| AC-06 | Atacante en la ruta de red | Observa o altera tráfico TCP (LAN/VPN comprometida) | Nula |
| AC-07 | Programa lanzado por un trabajo | Corre con el uid del daemon y puede hacer lo que ese usuario | Baja |

## 4. Superficie de ataque y fronteras de confianza

```mermaid
flowchart LR
    subgraph Local["Máquina del daemon"]
        U["AC-02 cliente local"] -->|"socket Unix"| D
        L["AC-04 usuario local"] -.->|"/tmp, socket, datos"| D
        D["Daemon speedyG"] -->|"sh -c"| J["Trabajos (AC-07)"]
        D --> P[("speedyg.db / scheduler.json")]
        D --> E[("events.jsonl")]
    end
    R["AC-03 remoto autorizado"] -->|"TCP sin TLS + allow-list"| D
    N["AC-05 host no autorizado"] -.->|"TCP rechazado por IP"| D
    W["AC-06 atacante en la red"] -.->|"escucha o altera TCP"| R
```

| Superficie | Exposición por defecto | Controles | Estado |
| --- | --- | --- | --- |
| Socket Unix `/tmp/speedyg.sock` | Siempre activo | Permisos del sistema de archivos. El código **no** fija permisos ni propietario | Brecha: ver T-02 |
| Listener TCP `127.0.0.1:7878` | Activo (`tcp_enabled=true`), solo loopback | Allow-list, rechazo de rangos públicos, bloqueo temporal | Verificado, ver T-01 |
| Parser de mensajes | Ambos transportes | Tamaño, UTF-8, caracteres de control, versión de protocolo | Verificado, ver T-04 |
| Ejecución de comandos | Todo trabajo aceptado | Ninguno más allá de aceptar al cliente | Aceptado por diseño, ver T-03 |
| Directorio de datos `/tmp/speedyg-data` | Se crea al arrancar | Permisos heredados de `umask` | Brecha: ver T-09 |
| Persistencia (`speedyg.db`, `scheduler.json`) | Ruta de `SPEEDYG_DB`/`SPEEDYG_JSON`; por defecto, directorio de trabajo del proceso | Escritura temporal y renombrado | Ver T-09 y T-11 |
| Variables de entorno `SPEEDYG_*` y flags | Las controla el operador | Validación al arrancar ([`Config::validate`](../../src/config.rs)) | Verificado en TC-013 |

## 5. Supuestos

1. El sistema operativo y el kernel son confiables y están actualizados.
2. El operador arranca el daemon con una cuenta **sin privilegios** (ver §7).
3. Cualquier cliente autorizado puede ejecutar cualquier comando con los privilegios del daemon. El servicio no pretende impedirlo (T-03).
4. La red autorizada es LAN o VPN. [ADR-06](../decisions/ADR-06-ProtocoloRed.md) acepta TCP sin TLS y delega el cifrado en un túnel SSH o en la VPN.
5. No hay autenticación de clientes. El control de acceso es la IP de origen (TCP) o el permiso de archivo (Unix).

## 6. Amenazas y mitigaciones

Estado: **Mitigada** (control verificado), **Parcial** (control existe pero hay una brecha), **Aceptada** (decisión de diseño con riesgo residual), **Brecha** (sin control o sin verificar).

### T-01 Acceso no autorizado por red (AC-05, AC-06)

Un host fuera de la red autorizada envía comandos por TCP.

| Mitigación | Dónde | Verificación |
| --- | --- | --- |
| Escucha por defecto solo en `127.0.0.1` | `DEFAULT_SPEEDYG_TCP_HOST` en [`src/config.rs`](../../src/config.rs) | [TC-011](../../verif/test-cases/TC-011.md) y [TC-013](../../verif/test-cases/TC-013.md) (run `20261201-010011-7812`, `20261201-025631-15133`) |
| Un `tcp_host` que no es loopback exige allow-list; el daemon no arranca sin ella | `Config::validate` | TC-011, TC-013 bloque A |
| La allow-list rechaza rangos públicos (por ejemplo `8.8.8.8/32`, `0.0.0.0/0`) | `IpNetwork::includes_public_space` | Pruebas unitarias en `config.rs` (`cargo test`) |
| Una IP fuera de la allow-list se cierra antes de leer datos y se registra | `TcpAccessGuard::evaluate` | TC-011 (rechazo y registro) |
| Bloqueo temporal tras N rechazos (5 y 60 s por defecto) | `TcpAccessGuard` | Solo pruebas unitarias en `main.rs`; ningún TC lo ejercita contra un daemon real |
| Un `tcp_host` privado solo escucha en esa IP | `TcpListener::bind` | TC-011 (`bind-privado.txt`) |

**Estado: Parcial.** La IP no es una identidad: cualquier equipo o proceso de un host autorizado entra. Un `tcp_host` `0.0.0.0` o `::` con allow-list **sí se acepta** (hay una prueba unitaria que lo exige), así que el puerto queda abierto en todas las interfaces y el filtro ocurre después de aceptar la conexión TCP. Evidencia: inspección de `Config::validate` y de la prueba `allows_non_loopback_with_cidr_allowlist`. Riesgos asociados: R-04 en el [registro de riesgos](../../project-management/risk%20register.md).

### T-02 Acceso no autorizado por el socket Unix (AC-04)

Otro usuario local se conecta a `/tmp/speedyg.sock` y ejecuta comandos como el dueño del daemon.

| Mitigación | Dónde | Verificación |
| --- | --- | --- |
| Para conectarse a un socket Unix se necesita permiso de escritura sobre el archivo | Kernel | **Sin evidencia** de los permisos reales |

**Estado: Brecha.** El código llama a `UnixListener::bind` y no ejecuta `chmod` ni `umask`. El modo del socket depende del `umask` del proceso: con `022` solo el dueño puede conectarse; con `002` (el valor que sugiere la salida de `ls -l` en §8.2) el grupo también. Ninguna corrida registra `stat` del socket. Ver §8.3 para capturarlo. Riesgo: R-06.

### T-03 Ejecución de comandos arbitrarios e inyección (AC-02, AC-03, AC-07)

Un cliente autorizado, o alguien que pasó T-01 o T-02, ejecuta código arbitrario. El comando se pasa como `sh -c "<programa> <args>"`.

| Mitigación | Dónde | Verificación |
| --- | --- | --- |
| Rechazo de caracteres de control y bytes nulos | `handle_client` | TC-012 bloque E (run `20261129-191206-8478`) |
| Límite de 32 argumentos y 256 bytes por argumento | `parse_with_limits` | Inspección; TC-012 prueba el tamaño del mensaje, no los argumentos |
| Palabras reservadas (`status`, `health`, `cancel`, `help`, `output`) validan sus argumentos | `validate_command` | [TC-015](../../verif/test-cases/TC-015.md) bloque E (run `20261201-023742-12149`) para `status`, `cancel` y `health`; `output`, por inspección |
| Cada trabajo en su propio grupo de procesos | `command.process_group(0)` | TC-005 (run `20261128-180939-46875`) |

**Estado: Aceptada.** El parser separa por espacios y **no filtra metacaracteres de shell** (`;`, `|`, `$(...)`, `>`), y la tubería y el encadenamiento están documentados como funcionalidad ([`README.md` §4](README.md)). Por eso la autorización de clientes es la única defensa: quien puede enviar un trabajo ya tiene ejecución de código con el uid del daemon. No se considera una vulnerabilidad de inyección sino una propiedad de diseño. Evidencia: inspección de `parse`, `get_command_line` y `spawn_cmd`. Riesgo: R-04.

### T-04 Denegación de servicio por mensajes (AC-02, AC-03)

| Mitigación | Dónde | Verificación |
| --- | --- | --- |
| Mensaje máximo de 65 536 bytes (`max_message_bytes`) | `read_message_line` | TC-012 con un mensaje de 1 048 576 bytes (run `20261129-191206-8478`) |
| UTF-8 inválido y mensaje vacío rechazados sin cerrar el servicio | `read_message_line`, `handle_client` | TC-012 |
| Mensaje incompleto (sin `\n`) descartado sin efecto | `read_message_line` | [TC-019](../../verif/test-cases/TC-019.md) (run `20261201-020555-9635`) |

**Estado: Parcial.** `read_message_line` llama a `read_until(b'\n', ...)` y compara con `max_message_bytes` **después** de que la línea completa está en memoria. Una conexión que envía bytes sin `\n` puede acumular memoria hasta que venza `idle_timeout_secs` (300 s por defecto, contado sobre la lectura completa del mensaje, no por byte). TC-012 prueba un mensaje grande **con** `\n`, no uno sin fin. Evidencia: inspección; no probado. Riesgo: R-08.

### T-05 Denegación de servicio por conexiones (AC-03, AC-05)

| Mitigación | Dónde | Verificación |
| --- | --- | --- |
| Máximo de 128 clientes simultáneos; el adicional recibe `servidor saturado` | `try_spawn_client` (`max_concurrent_clients`) | [TC-025](../../verif/test-cases/TC-025.md): **sin PASS**, está en `KNOWN_FAILS` de [`run-all.sh`](../../verif/scripts/run-all.sh) y sus dos corridas guardadas son FAIL |
| Cierre por inactividad a los 300 s | `handle_client` (`idle_timeout_secs`) | Sin TC ni prueba unitaria |
| IPs no autorizadas se cierran antes de ocupar un cupo | `TcpAccessGuard` | TC-011 |

**Estado: Parcial.** El límite de clientes no tiene una corrida PASS. Un cliente autorizado puede ocupar los 128 cupos y dejar fuera al resto durante hasta 300 s por conexión. El mapa de intentos rechazados por IP (`attempts`) no tiene expiración ni tope de tamaño; solo crece con IPs distintas que completan el handshake TCP. Evidencia: inspección. Riesgo: R-08.

### T-06 Denegación de servicio por trabajos y recursos (AC-02, AC-03, AC-07)

| Mitigación | Dónde | Verificación |
| --- | --- | --- |
| Cola acotada (`queue_cap`) con rechazo explícito | `Scheduler::add_job` | [TC-016](../../verif/test-cases/TC-016.md) (run `20261121-194424-59852`) |
| Procesos simultáneos acotados (`max_current`) | `despachar` | [TC-002](../../verif/test-cases/TC-002.md) |
| Salida por trabajo acotada (1 000 000 bytes, compartidos entre stdout y stderr) | `read_limited` | Inspección; ningún TC prueba el truncamiento |
| Historial acotado (`max_completed_jobs`, 1000) | `Scheduler::complete_job` | Inspección |
| Cancelación con `SIGTERM` y escalado a `SIGKILL` | `Executor::kill_process_group` | [TC-005](../../verif/test-cases/TC-005.md), TC-021 (ver la matriz para su estado) |

**Estado: Parcial.** No hay límite de CPU, memoria, disco ni duración por trabajo, y no hay aislamiento. Un trabajo puede consumir todos los recursos de la cuenta. Con los valores por defecto el historial puede ocupar del orden de 1 GB (1000 trabajos por 1 MB) y se reescribe completo en `scheduler.json` en cada cambio. Riesgo: R-09. Un proceso que invoque `setsid()` escapa a la cancelación (R-01, [ADR-05](../decisions/ADR-05-Concurrencia.md)).

### T-07 Fuga de información en logs, estado y respuestas (AC-04, AC-03)

| Mitigación | Dónde | Verificación |
| --- | --- | --- |
| `events.jsonl` registra el nombre del programa, no sus argumentos, y no registra la allow-list, el socket ni el directorio de datos | `event_logger.info("job_queued", ...)` | TC-005 §«Revisión de datos sensibles (RNF-15)» (run `20261128-180939-46875`) |
| Los rechazos de IP guardan la IP y no el contenido del mensaje | `tcp_connection_rejected` | TC-011 |

**Estado: Parcial.** La revisión de RNF-15 cubrió solo `events.jsonl` con comandos de prueba sin secretos (lo dice TC-005). Por inspección hay otros sitios donde los argumentos sí aparecen:

- `info!("Job #{} ejecutando: {}", ...)` escribe la línea de comando **completa** en la salida de `tracing` (`daemon.log`).
- `status <id>` devuelve el comando y la salida de cualquier trabajo a cualquier cliente. No hay propietarios por trabajo.
- `speedyg.db` y `scheduler.json` guardan comando y salida en texto plano.
- Un argumento de más de 256 bytes genera un mensaje de error que **repite el argumento**, y ese mensaje va a `events.jsonl` y, vía `recent_errors`, a la respuesta de `health`.

Quien necesite pasar secretos a un trabajo no debería hacerlo por argumentos. Riesgo: R-07.

### T-08 Escalada de privilegios (AC-07, AC-04)

| Mitigación | Dónde | Verificación |
| --- | --- | --- |
| El daemon no requiere root ni capacidades; solo abre un socket Unix, un puerto no privilegiado (7878) y archivos en rutas del usuario | [`src/main.rs`](../../src/main.rs), [`src/config.rs`](../../src/config.rs) | [TC-014](../../verif/test-cases/TC-014.md) (`id.txt`: `id -u = 1000`); archivos del daemon creados por un usuario no root (§8.1) |
| Los trabajos corren con el uid del daemon, sin cambiar de usuario | `Executor::spawn_cmd` | Inspección |
| Sin binarios `setuid` ni cambios de uid en el código | Todo `src/` | Inspección (`grep` de `setuid`, `geteuid`, `set_permissions` sin resultados) |

**Estado: Parcial.** Nada impide arrancar el daemon como root: el código no comprueba `geteuid` y, si el operador lo hace, **todos los trabajos corren como root**. TC-014 comprueba que la *construcción* no sea root, no que el daemon lo evite. Los hijos heredan el entorno completo (no hay `env_clear`) y ningún límite `rlimit`. Riesgo: R-10.

### T-09 Manipulación de rutas por defecto en `/tmp` (AC-04)

El socket y el directorio de datos por defecto están en `/tmp`, un directorio compartido.

| Mitigación | Dónde | Verificación |
| --- | --- | --- |
| Rutas configurables (`--socket`, `--data-dir`, `SPEEDYG_DB`, `SPEEDYG_JSON`) | `Config` | TC-013 bloques B y C |
| Los TC usan rutas únicas creadas con `mktemp` | [`lib/common.sh`](../../verif/scripts/lib/common.sh) | Todos los TC |

**Estado: Brecha.** Con los valores por defecto, por inspección:

- `create_dir_all` no corrige permisos ni propietario si `/tmp/speedyg-data` ya existe; otro usuario podría haberlo creado antes y leer `events.jsonl` o reemplazar archivos.
- Al arrancar, el daemon borra lo que haya en la ruta del socket (`fs::remove_file`). Con el bit *sticky* de `/tmp` fallaría si el archivo es de otro usuario, lo que bloquea el arranque.
- `speedyg.db` y `scheduler.json` **no** viven en `data_dir` por defecto: `SPEEDYG_DB` y `SPEEDYG_JSON` valen por defecto `speedyg.db` y `scheduler.json` relativos al directorio de trabajo del proceso. Solo `events.jsonl` va a `data_dir`.

Riesgo: R-06. Mitigación recomendada: §7.

### T-10 Cancelación o señales sobre procesos ajenos (AC-02)

| Mitigación | Dónde | Verificación |
| --- | --- | --- |
| Las señales van al grupo de procesos del trabajo (PGID propio) | `kill_process_group` | TC-005, [TC-017](../../verif/test-cases/TC-017.md) |
| Cancelación idempotente y con rechazo explícito si el trabajo ya terminó | `cancel` en `main.rs` | TC-005 |

**Estado: Mitigada**, con la limitación `setsid()` (R-01).

### T-11 Interceptación o alteración del tráfico TCP (AC-06)

**Estado: Aceptada.** El tráfico TCP no está cifrado ni autenticado ([ADR-06](../decisions/ADR-06-ProtocoloRed.md)). Un atacante en la ruta puede leer comandos y salidas o inyectar comandos si se coloca entre un cliente autorizado y el daemon. La decisión es usar VPN o túnel SSH y no exponer el puerto a redes no confiables. No hay mitigación en el código ni TC que la verifique, salvo que TC-010 y TC-011 prueban el flujo remoto en una red privada. Riesgo: R-05.

### T-12 Alteración o pérdida del estado persistido (AC-04, caída del proceso)

| Mitigación | Dónde | Verificación |
| --- | --- | --- |
| JSON escrito a un archivo temporal y luego renombrado; SQLite con transacciones | [`src/persistence.rs`](../../src/persistence.rs) | [TC-007](../../verif/test-cases/TC-007.md), [TC-022](../../verif/test-cases/TC-022.md) |
| Trabajos `Running` pasan a `Interrupted` al reiniciar | `recuperar_tras_reinicio` | TC-007 |

**Estado: Parcial.** Existe un defecto conocido de recuperación (issue #147, R-02). No hay verificación de integridad contra alteración intencional: quien pueda escribir `speedyg.db` o `scheduler.json` cambia lo que el daemon recupera.

## 7. Mínimo privilegio (RNF-16)

**Aplicado en el código:**

- Sin `setuid`, sin cambio de uid y sin capacidades; el puerto por defecto (7878) no es privilegiado.
- TCP limitado a loopback por defecto y sin allow-list no se puede abrir a otra interfaz.
- Las señales de cancelación se limitan al grupo de procesos de cada trabajo.

**Recomendado al desplegar (no verificado por ningún TC):**

1. Ejecutar el daemon con una cuenta dedicada y sin privilegios; nunca como root.
2. Arrancar con `umask 077` o crear antes el directorio de datos con modo `0700` y propietario del daemon.
3. Usar rutas que no estén en `/tmp`: por ejemplo `--socket` y `--data-dir` dentro de un directorio privado del usuario, y fijar `SPEEDYG_DB` y `SPEEDYG_JSON` dentro de ese directorio.
4. Si no se usa acceso remoto, arrancar con `--disable-tcp`.
5. Si se usa, listar IPs individuales (`/32`) en `--tcp-allowlist` y preferir `tcp_host` igual a la IP privada o de VPN, no `0.0.0.0`.
6. No pasar secretos como argumentos de un trabajo.

## 8. Evidencia

### 8.1 El proceso no corre como root (RNF-03)

| Evidencia | Qué muestra | Límite |
| --- | --- | --- |
| [`verif/results/TC-014/20261128-230022-33649/id.txt`](../../verif/results/TC-014/20261128-230022-33649/id.txt) | `id -u = 1000` al ejecutar la construcción | Cubre el script de construcción, no el daemon |
| [`verif/results/TC-013/20261201-025631-15133/data-dir.txt`](../../verif/results/TC-013/20261201-025631-15133/data-dir.txt) | Los archivos que creó el daemon pertenecen a `elataa`, no a `root` | Prueba indirecta; no registra `ps` del proceso |

No hay una captura directa del uid del proceso `speedyG` (§8.3).

### 8.2 Permisos observados del directorio de datos

Salida de `ls -l` del directorio de datos tras una corrida de TC-013 (run `20261201-025631-15133`):

| Archivo | Modo | Propietario |
| --- | --- | --- |
| `events.jsonl` | `-rw-rw-r--` | `elataa:elataa` |
| `scheduler.json` | `-rw-rw-r--` | `elataa:elataa` |
| `speedyg.db` | `-rw-r--r--` | `elataa:elataa` |

Lectura: los archivos son legibles por **cualquier usuario** de la máquina (`r--` para otros) y `events.jsonl` y `scheduler.json` son escribibles por el grupo. La diferencia entre ambos modos sugiere `umask 002` y que SQLite crea su archivo con `0644`. Es una inferencia. El código no fija permisos. Que los archivos sean legibles por otros es el hallazgo que motiva las recomendaciones 2 y 3 de §7.

### 8.3 Evidencia pendiente

**No hay captura de los permisos del socket ni del directorio de datos ni del uid del daemon.** Para completarla, en una corrida de cualquier TC con el daemon activo:

```bash
PID="$(pgrep -x speedyG | head -1)"
ps -o pid=,uid=,user=,cmd= -p "$PID"                    # uid del daemon (RNF-03)
stat -c '%A %U:%G %n' "$SOCKET" "$DATA_DIR"             # socket y directorio de datos
stat -c '%A %U:%G %n' "$DATA_DIR"/*                     # archivos dentro del directorio
```

El resultado debe guardarse en `verif/results/<TC>/<run-id>/` y citarse aquí.

## 9. Límites conocidos y riesgos residuales

Detalle y estado en el [registro de riesgos](../../project-management/risk%20register.md).

| Límite | Riesgo | Decisión |
| --- | --- | --- |
| Sin autenticación: cualquier cliente que pase el control de acceso ejecuta comandos como el usuario del daemon | R-04 | Aceptado ([ADR-06](../decisions/ADR-06-ProtocoloRed.md), [`README.md` §9](README.md)) |
| TCP sin cifrado; se delega en VPN o túnel SSH | R-05 | Aceptado ([ADR-06](../decisions/ADR-06-ProtocoloRed.md)) |
| Permisos del socket y de los datos dependen de `umask` y de `/tmp` | R-06 | En seguimiento; falta evidencia (§8.3) |
| Argumentos y salidas en `daemon.log`, `status` y archivos de persistencia | R-07 | En seguimiento |
| Línea de mensaje sin tope previo; cupos de clientes sin PASS en TC | R-08 | En seguimiento |
| Sin límites de CPU, memoria, disco ni tiempo por trabajo | R-09 | En seguimiento |
| El daemon puede arrancar como root | R-10 | En seguimiento |
| Procesos que invocan `setsid()` escapan a la cancelación | R-01 | Aceptado ([ADR-05](../decisions/ADR-05-Concurrencia.md)) |
| Defecto de recuperación tras corrupción de `speedyg.db` | R-02 | Aceptado (issue #147) |

La decisión «Aceptado» de R-04 y R-05 está respaldada por documentos existentes. Las demás entradas están «En seguimiento» porque nadie las ha aceptado de forma explícita; el equipo debe decidir.

## 10. Trazabilidad con la verificación

| Amenaza | TC o issue que verifica la mitigación | Estado |
| --- | --- | --- |
| T-01 | TC-011, TC-013, A3-09 | PASS |
| T-02 | Ninguno | Sin verificación |
| T-03 | TC-005 (grupo de procesos), TC-012 (caracteres de control) | PASS; sin TC de metacaracteres |
| T-04 | TC-012, TC-019 | PASS; sin TC de mensaje sin fin |
| T-05 | TC-025 | Sin PASS (KNOWN-FAIL) |
| T-06 | TC-002, TC-016, TC-005 | PASS; sin TC de truncamiento de salida |
| T-07 | TC-005 (solo `events.jsonl`) | PASS parcial |
| T-08 | TC-014 (solo construcción), TC-013 (propietario de los archivos) | PASS parcial |
| T-09 | TC-013 (rutas configurables) | Parcial |
| T-10 | TC-005, TC-017 | PASS |
| T-11 | ADR-06; TC-010 y TC-011 prueban el flujo en red privada | Aceptado |
| T-12 | TC-007, TC-022, issue #147 | Ver la matriz de trazabilidad |

El estado vigente de cada caso está en la [matriz de trazabilidad](../../verif/verification-plan/traceability-matrix.md).
