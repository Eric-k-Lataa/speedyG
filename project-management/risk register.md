# Registro de Riesgos - Avance 03

## Objetivo

Identificar, evaluar y monitorear los riesgos técnicos y de gestión que permanecen pendientes o que surgieron durante el desarrollo de speedyG, incluyendo limitaciones conocidas, persistencia, recuperación, comunicación, seguridad y verificación.

---

### Probabilidad

| Valor | Significado |
|---------|---------|
| Baja | Poco probable |
| Media | Posible |
| Alta | Probable |

### Impacto

| Valor | Significado |
|---------|---------|
| Bajo | Afecta parcialmente una funcionalidad |
| Medio | Afecta múltiples funcionalidades |
| Alto | Compromete requisitos importantes |
| Crítico | Compromete la estabilidad o aceptación del proyecto |

---

## Registro de riesgos

| ID | Riesgo | Probabilidad | Impacto | Mitigación | Responsable | Estado | Referencia |
|---|---|---|---|---|---|---|---|
| R-01 | Los procesos que invocan `setsid()` pueden escapar al grupo de procesos y no recibir señales de cancelación. | Baja | Medio | Considerar la mitigacion durante la ejecución y cancelación de trabajos. | Uriel | Aceptado | ADR-05 |
| R-02 | El trabajo nuevo aceptado después de una recuperación por corrupción de `speedyg.db` puede perderse tras un segundo reinicio del demonio. | Media | Alto | Mantener identificado el defecto y documentar sus condiciones de reproducción. No se contempla su corrección. | Equipo | Aceptado | Issue #147, RNF-28, RNF-31 |
| R-03 | El demonio no puede iniciar porque la dirección o el puerto que intenta utilizar ya está ocupado (`Address already in use`). | Media | Alto | Verificar que no exista otra instancia del demonio utilizando la misma dirección o puerto y revisar la liberación de recursos después de detener el servicio. | Equipo | En seguimiento | Pendiente de Issue |
| R-04 | Cualquier cliente que pase el control de acceso (IP de la allow-list o permiso sobre el socket Unix) puede ejecutar comandos arbitrarios con los privilegios del usuario del demonio. No hay autenticación de clientes y el parser no filtra metacaracteres de shell. | Media | Crítico | Limitar el acceso a loopback, LAN o VPN con `tcp_allowlist`; no exponer el servicio a redes públicas; ejecutar el demonio con una cuenta sin privilegios. No se prevé añadir autenticación. | Erick | Aceptado | threat-model T-01 y T-03; ADR-06; TC-011, TC-013 (PASS) |
| R-05 | El tráfico TCP no está cifrado ni autenticado: un atacante en la ruta puede leer o inyectar comandos y salidas. | Baja | Alto | Usar VPN o túnel SSH para el acceso remoto, como indica ADR-06. Sin verificación en código. | Erick | Aceptado | threat-model T-11; ADR-06; TC-010, TC-011 (solo flujo en red privada) |
| R-06 | El socket y el directorio de datos por defecto están en `/tmp`, y el código no fija permisos ni propietario. Otro usuario local podría conectarse al socket, leer `events.jsonl` o suplantar el directorio. Los archivos de la corrida de TC-013 son legibles por otros usuarios (`-rw-r--r--`). | Media | Alto | Documentar el despliegue recomendado (`umask 077`, rutas fuera de `/tmp`, `SPEEDYG_DB` y `SPEEDYG_JSON` dentro del directorio de datos). Pendiente capturar `stat` del socket y del directorio, y decidir si el código debe fijar permisos. | Erick | En seguimiento | threat-model T-02 y T-09; RNF-16 |
| R-07 | Los argumentos de los trabajos y sus salidas pueden quedar expuestos en `daemon.log`, en la respuesta de `status` para cualquier cliente, en `speedyg.db` y `scheduler.json`, y en mensajes de error que repiten el argumento. | Media | Alto | Documentar que no deben pasarse secretos como argumentos. La revisión de RNF-15 solo cubrió `events.jsonl` con comandos sin secretos. | Erick | En seguimiento | threat-model T-07; TC-005; RNF-15 |
| R-08 | Un cliente puede agotar memoria o cupos: `read_until` acumula una línea sin `\n` hasta el cierre por inactividad (300 s) y 128 conexiones ocupan todos los cupos. El mapa de IPs rechazadas no tiene expiración. | Media | Medio | Mantener `max_concurrent_clients` e `idle_timeout_secs`. Pendiente una prueba de mensaje sin fin y un TC-025 en PASS. | Equipo | En seguimiento | threat-model T-04 y T-05; TC-012; TC-025 (KNOWN-FAIL) |
| R-09 | Un trabajo puede consumir CPU, memoria, disco o tiempo sin límite, y el historial puede ocupar del orden de 1 GB con los valores por defecto. | Media | Medio | Mantener `queue_cap`, `max_current`, `max_output_bytes` y `max_completed_jobs`. No hay límites por trabajo ni aislamiento. | Equipo | En seguimiento | threat-model T-06; TC-002, TC-016 |
| R-10 | El demonio puede arrancarse como root: el código no lo impide y todos los trabajos correrían como root. TC-014 solo comprueba que la construcción no sea root. | Baja | Crítico | Documentar el uso de una cuenta dedicada sin privilegios. Evaluar un rechazo explícito si `geteuid() == 0`. Pendiente capturar el uid del proceso. | Erick | En seguimiento | threat-model T-08; RNF-03, RNF-16; TC-014 |

---

## Resumen

| Estado | Cantidad |
|---------|---------|
| Aceptado | 4 |
| En seguimiento | 6 |
| **Total** | **10** |

---

## Consideraciones

- Se conservan únicamente los riesgos que continúan vigentes o que representan limitaciones conocidas del sistema.
- Los defectos que no serán corregidos se mantienen documentados como riesgos aceptados.
- Los riesgos resueltos durante avances anteriores se eliminan del registro actual.
- Cualquier nuevo defecto o limitación identificada deberá evaluarse para determinar si requiere incorporarse al registro.
- R-04 a R-10 provienen del modelo de amenazas (`docs/technical-guide/threat-model.md`, issue #125). Solo R-04 y R-05 cuentan con un documento que respalde su aceptación (ADR-06); el resto está «En seguimiento» hasta que el equipo decida aceptarlo o corregirlo.
- El resumen anterior indicaba 2 aceptados, 0 en seguimiento y 2 en total con tres filas; se corrigió el recuento.
