
# CR-001 — Unificación de nomenclatura en la salida del comando health

**Estado:** Aceptado  
**Fecha de documentación:** 30-11-2026  
**Tipo:** Corrección de defecto  
**Solicitante:** Cliente / equipo de verificación  
**Responsable:** Paola  
**Prioridad:** Alta

## 1. Descripción del cambio

Se solicita unificar la nomenclatura utilizada en la respuesta del comando `health` del daemon de speedyG.

Durante la ejecución del caso de prueba TC-001 se identificó una diferencia entre la salida real y la salida esperada:

- **Salida observada:** `OK: Daemon speedyG funcionando correctamente`
- **Salida esperada:** `OK: Daemon speedyg funcionando correctamente`

La diferencia se encuentra únicamente en el uso de mayúsculas y minúsculas en el nombre del servicio.

Se establece `speedyg` (todo en minúsculas) como nomenclatura oficial para esta respuesta.

## 2. Motivo de la solicitud

La inconsistencia provoca que TC-001 termine en FAIL, aunque el daemon responde correctamente y se encuentra funcionando.

Es necesario mantener una única salida oficial para evitar falsos resultados negativos durante la verificación y conservar la consistencia de la interfaz del servicio.

## 3. Requisitos relacionados

- **RNF-18:** relacionado con la confiabilidad y consistencia del servicio.
- **RNF-34:** relacionado con los criterios de calidad y verificación del sistema.

La corrección no modifica el comportamiento funcional del comando `health`, únicamente estandariza su mensaje de respuesta.

## 4. ADR afectados

No se identifican ADR que requieran modificaciones, debido a que el cambio no altera decisiones arquitectónicas, mecanismos de comunicación ni componentes del sistema.

## 5. Análisis de impacto técnico

| Elemento | Impacto |
|---|---|
| `src/main.rs` | Ajuste del mensaje devuelto por `health`. |
| Comando `health` | Mantiene su funcionalidad; se unifica la nomenclatura. |
| Protocolo de comunicación | Sin cambios estructurales. |
| Cliente CLI | Sin cambios funcionales. |
| Documentación | Se debe mantener la nomenclatura oficial `speedyg`. |
| Persistencia | Sin impacto. |

El cambio tiene un alcance reducido y no requiere modificaciones en la arquitectura del sistema.

## 6. Estimación

Se estima un esfuerzo bajo, debido a que la corrección consiste en modificar una cadena de texto y verificar nuevamente el caso de prueba afectado.

## 7. Impacto en calendario

El cambio representa un esfuerzo bajo y no requiere modificar el calendario general del proyecto.

La corrección se realizó como parte de los ajustes del PR #48. La documentación formal del Change Request se elaboró posteriormente, por lo que no debe interpretarse como una estimación previa a su implementación.

## 8. Riesgos

- Que existan otras salidas o documentos que utilicen una nomenclatura diferente.
- Que la matriz de verificación conserve una salida esperada desactualizada.
- Que se ejecute un binario anterior y se obtengan resultados inconsistentes.

El riesgo se considera bajo, ya que no se modifica la lógica de ejecución del servicio.

## 9. Cambios en pruebas y matriz de verificación

Se identifica TC-001 como el caso de prueba directamente afectado.

Las actividades de verificación contemplan:

- Actualizar la salida esperada para utilizar `speedyg`.
- Repetir TC-001 después de la corrección.
- Confirmar que el daemon responde con la nomenclatura oficial.
- Ejecutar pruebas de regresión para comprobar que el cambio no afecta otras operaciones.

La validación posterior a la corrección quedó registrada con resultado PASS en TC-001.

## 10. Registro del incidente

- **Síntoma:** TC-001 termina con resultado FAIL durante la verificación del comando `health`.
- **Evidencia:** la salida observada fue `OK: Daemon speedyG funcionando correctamente`, mientras que la salida esperada era `OK: Daemon speedyg funcionando correctamente`.
- **Hipótesis inicial:** existe una discrepancia entre la nomenclatura utilizada por la implementación y la definida en el caso de prueba.
- **Causa identificada:** inconsistencia en la cadena de respuesta del comando `health`, específicamente en el uso de mayúsculas y minúsculas del nombre del servicio.
- **Corrección:** unificación de la respuesta para utilizar `speedyg` en minúsculas.
- **Regresión:** se repitió TC-001 después de la corrección y se obtuvo resultado PASS.

## 11. Decisión

**Decisión: ACEPTADO.**

Se acepta la solicitud debido a que la inconsistencia genera un resultado negativo incorrecto durante la verificación del sistema.

Se establece `speedyg` en minúsculas como nomenclatura oficial en la respuesta del comando `health`.

La corrección fue implementada y validada.

## 11. Referencias

- [PR #48 — Capa de persistencia](https://github.com/Eric-k-Lataa/speedyG/pull/48)
- [Issue #50 — DEF-001: Inconsistencia en salida esperada del comando health](https://github.com/Eric-k-Lataa/speedyG/issues/50)
- [Issue #138 — A3-28: Change Request del cliente y análisis de impacto](https://github.com/Eric-k-Lataa/speedyG/issues/138)

