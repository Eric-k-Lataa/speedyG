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

---

## Resumen

| Estado | Cantidad |
|---------|---------|
| Aceptado | 2 |
| En seguimiento | 0 |
| **Total** | **2** |

---

## Consideraciones

- Se conservan únicamente los riesgos que continúan vigentes o que representan limitaciones conocidas del sistema.
- Los defectos que no serán corregidos se mantienen documentados como riesgos aceptados.
- Los riesgos resueltos durante avances anteriores se eliminan del registro actual.
- Cualquier nuevo defecto o limitación identificada deberá evaluarse para determinar si requiere incorporarse al registro.