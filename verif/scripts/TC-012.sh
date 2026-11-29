#!/bin/bash
# verif/scripts/TC-012.sh
#
# TC-012 — Fragmentación y desconexión
#
# Prerrequisito: cargo build (desde la raíz del repositorio) y python3.
#
# Uso:
#   bash verif/scripts/TC-012.sh
#   TC012_PENDING_PRS=1 bash verif/scripts/TC-012.sh   # ver "BLOCKED" abajo
#
# Códigos de salida: 0 = PASS, 1 = FAIL, 3 = BLOCKED.
#
# Requisitos evaluados:
#   - RF-21 : el protocolo delimita mensajes, identifica errores y tolera
#             lecturas o escrituras parciales.
#   - RF-22 : una desconexión del cliente no termina el servicio ni corrompe
#             trabajos.
#   - RNF-14: se validan longitud y formato de los mensajes de red.
#   - RNF-24: el protocolo funciona con mensajes fragmentados y múltiples
#             solicitudes secuenciales.
#
# Formato de mensaje: cada mensaje es una línea con el sobre JSON del
# protocolo, {"version":"<major>.<minor>","command":"<comando>"}.
# Delimitador de mensajes: docs/technical-guide/protocol.md §3.2 define el salto
# de línea (\n). Se toma de TC012_DELIM (por defecto, \n).
#
# BLOCKED: las comprobaciones que dependen de los PR de A3-04 (framing) y
# A3-05 (validación) se registran como FAIL. Con TC012_PENDING_PRS=1 se
# registran como BLOCKED mientras esos PR no estén integrados.
#
# Resultados en:
#   verif/results/TC-012/<AAAAMMDD-HHMMSS-PID>/

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

PROBE_PY="$SCRIPT_DIR/lib/net_probe.py"
DELIM="${TC012_DELIM:-\\n}"
OVERSIZE_BYTES=1048576   # 1 MiB

setup_run_env "TC-012"

if ! command -v python3 &>/dev/null; then
    block "python3 no disponible; no se pueden enviar mensajes fragmentados"
    finish_run
fi

PAYLOADS="$RUN_DIR/payloads"
mkdir -p "$PAYLOADS"
: > "$RUN_DIR/probes.txt"

# ── Helpers ──────────────────────────────────────────────────────────────────
# Envuelve un comando en el sobre JSON del protocolo (escapa \ y ").
msg() {
    local escaped
    escaped=$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')
    printf '{"version":"1.0","command":"%s"}' "$escaped"
}

# Sobre con versión arbitraria (solo para valores simples, sin escapes).
msg_v() { printf '{"version":"%s","command":"%s"}' "$1" "$2"; }

# probe <nombre> <archivo-payload> <whole|byte|random> [opciones de net_probe]
# Deja la respuesta en $RUN_DIR/<nombre>.resp y los metadatos en <nombre>.meta.
probe() {
    local name="$1" payload="$2" chunk="$3"; shift 3
    PROBE_RESP="$RUN_DIR/$name.resp"
    python3 "$PROBE_PY" --socket "$SOCKET" --payload-file "$payload" \
        --chunk "$chunk" "$@" > "$PROBE_RESP" 2> "$RUN_DIR/$name.meta"
    echo "$name: chunk=$chunk $(tr '\n' ' ' < "$RUN_DIR/$name.meta")" >> "$RUN_DIR/probes.txt"
}

# El servicio sigue vivo: el proceso existe y responde health.
service_alive() {
    kill -0 "$DAEMON_PID" 2>/dev/null || return 1
    health_is_ok "$(client health 2>&1)"
}

# Comprobación que depende de PR pendientes (A3-04 / A3-05).
expect() {
    if [[ "$2" -eq 0 ]]; then
        check "$1" 0
    elif [[ "${TC012_PENDING_PRS:-0}" == "1" ]]; then
        block "$1 (depende de los PR de A3-04/A3-05)"
    else
        check "$1" 1
    fi
}

# ¿La respuesta identifica el mensaje como error?
is_rejection() { grep -qiE 'error|rechaz' "$1"; }

# ¿La respuesta es un rechazo de protocolo (opcionalmente con un patrón extra)?
is_protocol_error() { grep -qE "Error de protocolo:.*${2:-}" "$1"; }

start_daemon

# ══ A. Mensaje fragmentado (RF-21, RNF-24) ═══════════════════════════════════
echo "" | tee -a "$LOG"
echo "[A] Mensaje fragmentado" | tee -a "$LOG"

printf '%s%b' "$(msg 'health')" "$DELIM" > "$PAYLOADS/health.bin"
printf '%s%b' "$(msg 'echo fragmentado')" "$DELIM" > "$PAYLOADS/echo.bin"

probe frag-whole-health "$PAYLOADS/health.bin" whole --eof
check "[A0] Referencia: 'health' en un solo envío recibe OK" \
    "$(health_is_ok "$(cat "$PROBE_RESP")" && echo 0 || echo 1)"

probe frag-byte-health "$PAYLOADS/health.bin" byte --eof
check "[A1] 'health' enviado byte a byte recibe la misma respuesta OK" \
    "$(health_is_ok "$(cat "$PROBE_RESP")" && echo 0 || echo 1)"

for seed in 1 2 3; do
    probe "frag-random-health-$seed" "$PAYLOADS/health.bin" random --seed "$seed" --eof
    check "[A2] 'health' en particiones aleatorias (semilla $seed) recibe OK" \
        "$(health_is_ok "$(cat "$PROBE_RESP")" && echo 0 || echo 1)"
done

probe frag-byte-echo "$PAYLOADS/echo.bin" byte --eof
check "[A3] 'echo fragmentado' enviado byte a byte se acepta como un único trabajo" \
    "$(grep -cE 'Job #[0-9]+' "$PROBE_RESP" | grep -qx 1 && echo 0 || echo 1)"

# ══ B. Solicitudes secuenciales en una conexión (RF-21, RNF-24) ══════════════
echo "" | tee -a "$LOG"
echo "[B] Solicitudes secuenciales en una conexión" | tee -a "$LOG"

H="$(msg 'health')"
printf '%s%b%s%b%s%b' "$H" "$DELIM" "$H" "$DELIM" "$H" "$DELIM" > "$PAYLOADS/seq.bin"

probe seq-whole "$PAYLOADS/seq.bin" whole
SEQ_OK="$(grep -c '^status=active$' "$PROBE_RESP" || true)"
expect "[B1] 3 solicitudes en una conexión reciben 3 respuestas, una por solicitud (recibidas: $SEQ_OK)" \
    "$([[ "$SEQ_OK" -eq 3 ]] && echo 0 || echo 1)"

probe seq-byte "$PAYLOADS/seq.bin" byte
SEQ_OK2="$(grep -c '^status=active$' "$PROBE_RESP" || true)"
expect "[B2] Las mismas 3 solicitudes enviadas byte a byte reciben 3 respuestas (recibidas: $SEQ_OK2)" \
    "$([[ "$SEQ_OK2" -eq 3 ]] && echo 0 || echo 1)"

# ══ C. Mensajes inválidos (RNF-14, RF-21) ════════════════════════════════════
echo "" | tee -a "$LOG"
echo "[C] Mensajes inválidos" | tee -a "$LOG"

{
    printf '{"version":"1.0","command":"echo '
    head -c "$OVERSIZE_BYTES" /dev/zero | tr '\0' 'a'
    printf '"}%b' "$DELIM"
} > "$PAYLOADS/oversize.bin"
probe invalid-oversize "$PAYLOADS/oversize.bin" whole --eof --idle 5
expect "[C1] Mensaje de $OVERSIZE_BYTES bytes identificado como error (RNF-14, longitud)" \
    "$(is_rejection "$PROBE_RESP" && echo 0 || echo 1)"
check "[C1] El protocolo se recupera: la siguiente solicitud válida responde OK" \
    "$(service_alive && echo 0 || echo 1)"

printf '{"version":"1.0","command":"echo \xff\xfe\xfd"}%b' "$DELIM" > "$PAYLOADS/utf8.bin"
probe invalid-utf8 "$PAYLOADS/utf8.bin" whole --eof
expect "[C2] UTF-8 inválido identificado como error (RNF-14, formato)" \
    "$(is_rejection "$PROBE_RESP" && echo 0 || echo 1)"
check "[C2] El protocolo se recupera: la siguiente solicitud válida responde OK" \
    "$(service_alive && echo 0 || echo 1)"

# Mensaje vacío = línea vacía (solo "\n"). Una conexión sin bytes no es un mensaje:
# el daemon la cierra sin responder (protocol.md §6.5) y se cubre en D1.
printf '%b' "$DELIM" > "$PAYLOADS/empty.bin"
probe invalid-empty "$PAYLOADS/empty.bin" whole --eof
expect "[C3] Mensaje vacío (solo salto de línea) identificado como error (RNF-14, formato)" \
    "$(is_rejection "$PROBE_RESP" && echo 0 || echo 1)"
check "[C3] El protocolo se recupera: la siguiente solicitud válida responde OK" \
    "$(service_alive && echo 0 || echo 1)"

# ══ D. Desconexión del cliente (RF-22) ═══════════════════════════════════════
echo "" | tee -a "$LOG"
echo "[D] Desconexión del cliente" | tee -a "$LOG"

# Un trabajo aceptado antes de las desconexiones: no debe corromperse.
OUT_JOB="$(client sleep 30 2>&1)"
JOB_ID="$(grep -oE 'Job #[0-9]+' <<< "$OUT_JOB" | grep -oE '[0-9]+' | head -1 || true)"
echo "$OUT_JOB" > "$RUN_DIR/job-before.txt"
check "[D0] Trabajo de referencia aceptado antes de desconectar clientes (id: ${JOB_ID:-ninguno})" \
    "$([[ -n "$JOB_ID" ]] && echo 0 || echo 1)"

# D1. Corte antes de enviar: conecta y cierra sin enviar nada.
: > "$PAYLOADS/none.bin"
probe disc-before "$PAYLOADS/none.bin" whole --idle 0.2
check "[D1] Servicio activo tras un cliente que se desconecta antes de enviar" \
    "$(service_alive && echo 0 || echo 1)"

# D2. Corte a medias: envía medio mensaje (JSON incompleto) y cierra.
printf '{"version":"1.0","comm' > "$PAYLOADS/half.bin"
probe disc-half "$PAYLOADS/half.bin" whole --idle 0.2
check "[D2] Servicio activo tras un cliente que se desconecta a medio mensaje" \
    "$(service_alive && echo 0 || echo 1)"

# D3. Corte esperando respuesta: envía mensaje completo y cierra sin leer.
probe disc-waiting "$PAYLOADS/echo.bin" whole --idle 0.0
check "[D3] Servicio activo tras un cliente que se desconecta esperando respuesta" \
    "$(service_alive && echo 0 || echo 1)"

# El trabajo de referencia sigue en un estado coherente.
if [[ -n "$JOB_ID" ]]; then
    ST_AFTER="$(client status "$JOB_ID" 2>&1)"
    echo "$ST_AFTER" > "$RUN_DIR/job-after.txt"
    check "[D4] El trabajo #$JOB_ID sigue consultable en un estado válido tras las desconexiones" \
        "$(grep -qE "^Job #$JOB_ID:.*\[(Queued|Running|Succeeded|Failed|Canceled|Interrupted)" <<< "$ST_AFTER" && echo 0 || echo 1)"
fi

OUT_FINAL="$(client echo final 2>&1)"
echo "$OUT_FINAL" > "$RUN_DIR/final-echo.txt"
check "[D5] Se acepta un trabajo nuevo tras las desconexiones" \
    "$(grep -qE 'Job #[0-9]+' <<< "$OUT_FINAL" && echo 0 || echo 1)"

# ══ E. Sobre y versión del protocolo (RF-21, RNF-14) ═════════════════════════
echo "" | tee -a "$LOG"
echo "[E] Sobre y versión del protocolo" | tee -a "$LOG"

# E1. Texto plano, sin sobre JSON.
printf 'health%b' "$DELIM" > "$PAYLOADS/e-plain.bin"
probe proto-plain "$PAYLOADS/e-plain.bin" whole --eof
check "[E1] Texto plano sin sobre JSON se rechaza como error de protocolo" \
    "$(is_protocol_error "$PROBE_RESP" && echo 0 || echo 1)"

# E2. Versión mayor distinta.
printf '%s%b' "$(msg_v 2.0 health)" "$DELIM" > "$PAYLOADS/e-major.bin"
probe proto-major "$PAYLOADS/e-major.bin" whole --eof
check "[E2] Versión mayor incompatible (2.0) se rechaza" \
    "$(is_protocol_error "$PROBE_RESP" 'mayor' && echo 0 || echo 1)"

# E3. Versión menor superior a la del servidor.
printf '%s%b' "$(msg_v 1.99 health)" "$DELIM" > "$PAYLOADS/e-minor.bin"
probe proto-minor "$PAYLOADS/e-minor.bin" whole --eof
check "[E3] Versión menor no soportada (1.99) se rechaza" \
    "$(is_protocol_error "$PROBE_RESP" 'menor' && echo 0 || echo 1)"

# E4. Versión con formato inválido.
printf '%s%b' "$(msg_v abc health)" "$DELIM" > "$PAYLOADS/e-badver.bin"
probe proto-badver "$PAYLOADS/e-badver.bin" whole --eof
check "[E4] Versión con formato inválido ('abc') se rechaza" \
    "$(is_protocol_error "$PROBE_RESP" && echo 0 || echo 1)"

# E5. JSON válido pero sin el campo "command".
printf '%s%b' '{"version":"1.0"}' "$DELIM" > "$PAYLOADS/e-nocmd.bin"
probe proto-nocmd "$PAYLOADS/e-nocmd.bin" whole --eof
check "[E5] JSON sin campo 'command' se rechaza como error de protocolo" \
    "$(is_protocol_error "$PROBE_RESP" && echo 0 || echo 1)"

# E6. Sobre válido con comando vacío: debe identificarse como vacío.
printf '%s%b' "$(msg_v 1.0 '')" "$DELIM" > "$PAYLOADS/e-emptycmd.bin"
probe proto-emptycmd "$PAYLOADS/e-emptycmd.bin" whole --eof
check "[E6] Sobre válido con comando vacío se identifica como vacío" \
    "$(grep -qiE 'vac[ií]o' "$PROBE_RESP" && echo 0 || echo 1)"

# E7. Carácter de control escapado dentro del comando (\u0000). La validación
# de caracteres de control debe aplicarse al comando ya decodificado.
printf '%s%b' '{"version":"1.0","command":"echo a\u0000b"}' "$DELIM" > "$PAYLOADS/e-ctrl.bin"
probe proto-ctrl "$PAYLOADS/e-ctrl.bin" whole --eof
expect "[E7] Carácter de control escapado en el comando se rechaza (RNF-14)" \
    "$(is_rejection "$PROBE_RESP" && echo 0 || echo 1)"

# E8. Tras un error de protocolo, la MISMA conexión sigue atendiendo solicitudes.
printf 'basura%b%s%b' "$DELIM" "$(msg 'health')" "$DELIM" > "$PAYLOADS/e-recover.bin"
probe proto-recover "$PAYLOADS/e-recover.bin" whole
E8_OK="$(grep -c '^status=active$' "$PROBE_RESP" || true)"
check "[E8] Tras un error de protocolo, la misma conexión responde la siguiente solicitud (recibidas: $E8_OK)" \
    "$([[ "$E8_OK" -eq 1 ]] && echo 0 || echo 1)"

check "[E9] Servicio activo tras los mensajes de protocolo inválidos" \
    "$(service_alive && echo 0 || echo 1)"

[[ -n "$JOB_ID" ]] && client cancel "$JOB_ID" >/dev/null 2>&1

finish_run
