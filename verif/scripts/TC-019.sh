#!/bin/bash
# verif/scripts/TC-019.sh
#
# TC-019 — Desconexión durante una solicitud
#
# Prerrequisito: cargo build (desde la raíz del repositorio) y python3.
#
# Uso:
#   bash verif/scripts/TC-019.sh
#
# Códigos de salida: 0 = PASS, 1 = FAIL, 3 = BLOCKED.
#
# Requisitos evaluados (context/05, TC-019 → RF-28, RF-22):
#   - RF-28 : si un cliente se desconecta durante una solicitud, el servicio
#             conserva un estado coherente y documenta si la operación fue
#             aceptada, rechazada o quedó sin efecto.
#   - RF-22 : las desconexiones del cliente no terminan el servicio ni corrompen
#             trabajos.
#
# Criterio de coherencia (se deriva de RF-28, no del código): cada solicitud
# interrumpida deja EXACTAMENTE uno de dos resultados: el trabajo existe una sola
# vez (aceptada) o no existe (sin efecto/rechazada). Nunca duplicado, nunca a
# medias, y los IDs no se repiten. El resultado observado se registra en
# outcomes.txt y debe estar documentado (docs/technical-guide/protocol.md).
#
# Formato de mensaje (ADR-06): línea JSON delimitada por \n
#     {"version":"<major>.<minor>","command":"<comando>"}
# La versión se lee de src/protocol.rs (proto_version en lib/common.sh).
#
# Resultados en:
#   verif/results/TC-019/<AAAAMMDD-HHMMSS-PID>/

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

ABORT_PY="$SCRIPT_DIR/lib/net_abort.py"
PROTO_DOC="$REPO_ROOT/docs/technical-guide/protocol.md"
TCP_HOST="127.0.0.1"
BURST_N=20
LONG_SLEEP=3019        # argumento único para localizar el proceso hijo con pgrep

setup_run_env "TC-019"

if ! command -v python3 &>/dev/null; then
    block "python3 no disponible; no se pueden provocar desconexiones controladas"
    finish_run
fi

PROTO_VER="$(proto_version)" || {
    block "no se pudo leer la versión del protocolo de src/protocol.rs"
    finish_run
}

TCP_PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null)"
if [[ -z "$TCP_PORT" ]]; then
    block "no se pudo obtener un puerto TCP libre"
    finish_run
fi

PAYLOADS="$RUN_DIR/payloads"
mkdir -p "$PAYLOADS"
: > "$RUN_DIR/aborts.txt"
: > "$RUN_DIR/outcomes.txt"

{
    echo "proto_version=$PROTO_VER"
    echo "tcp_addr=$TCP_HOST:$TCP_PORT"
    echo "burst_n=$BURST_N"
} >> "$RUN_DIR/environment.txt"

# ── Helpers ──────────────────────────────────────────────────────────────────
# Sobre JSON del protocolo (escapa \ y ").
msg() {
    local c="${1//\\/\\\\}"
    c="${c//\"/\\\"}"
    printf '{"version":"%s","command":"%s"}' "$PROTO_VER" "$c"
}

# abort <nombre> <unix|tcp> <archivo-payload> [opciones de net_abort.py]
# Envía el payload y cierra sin leer la respuesta.
abort() {
    local name="$1" tr="$2" payload="$3"; shift 3
    local -a target
    if [[ "$tr" == "tcp" ]]; then target=(--tcp "$TCP_HOST:$TCP_PORT"); else target=(--socket "$SOCKET"); fi
    python3 "$ABORT_PY" "${target[@]}" --payload-file "$payload" "$@" \
        2> "$RUN_DIR/abort-$name.meta" > /dev/null
    echo "$name ($tr): $(tr '\n' ' ' < "$RUN_DIR/abort-$name.meta")" >> "$RUN_DIR/aborts.txt"
}

# payload con salto de línea (mensaje completo) o sin él (incompleto).
write_msg() {   # write_msg <archivo> <comando> [nl]
    if [[ "${3:-nl}" == "nl" ]]; then printf '%s\n' "$(msg "$2")" > "$1"; else printf '%s' "$(msg "$2")" > "$1"; fi
}

service_alive() { kill -0 "$DAEMON_PID" 2>/dev/null && health_is_ok "$(client health 2>&1)"; }
job_id() { grep -oE 'Job #[0-9]+' <<< "$1" | head -1 | grep -oE '[0-9]+'; }
STATUS_ALL() { client status 2>&1; }
count_marker() { STATUS_ALL | grep -c "$1" || true; }   # trabajos cuyo comando contiene el marcador
VALID_STATE='\[(Queued|Running|Succeeded|Failed|Canceled|Interrupted)'

# Espera a que no queden trabajos Queued/Running con el marcador (máx. 15 s).
settle() {
    local i=0
    while [[ $i -lt 15 ]]; do
        STATUS_ALL | grep "$1" | grep -qE '\[(Queued|Running)' || return 0
        sleep 1; i=$((i + 1))
    done
}

# Registra el resultado observado de una solicitud interrumpida y comprueba que
# es coherente (0 o 1 trabajo, nunca más). Uso: outcome <id> <marcador> <desc>
outcome() {
    local id="$1" marker="$2" desc="$3" n result
    n="$(count_marker "$marker")"
    case "$n" in
        0) result="sin_efecto" ;;
        1) result="aceptada" ;;
        *) result="INCOHERENTE($n)" ;;
    esac
    echo "$id marcador=$marker trabajos=$n resultado=$result" >> "$RUN_DIR/outcomes.txt"
    check "[$id] $desc: estado coherente (0 o 1 trabajo, observado: $n → $result)" \
        "$([[ "$n" -le 1 ]] && echo 0 || echo 1)"
    OUTCOME_RESULT="$result"
}

# El resultado observado debe estar documentado en protocol.md (RF-28).
documented() {   # documented <id> <resultado> <patrón-aceptada> <patrón-sin-efecto> <desc>
    local id="$1" res="$2" pat_acc="$3" pat_none="$4" desc="$5"
    [[ -f "$PROTO_DOC" ]] || { block "[$id] no existe $PROTO_DOC; no se puede comprobar la documentación"; return; }
    case "$res" in
        aceptada)   check "[$id] $desc: la documentación describe el resultado observado (aceptada)" \
                        "$(grep -qiE "$pat_acc" "$PROTO_DOC" && echo 0 || echo 1)" ;;
        sin_efecto) check "[$id] $desc: la documentación describe el resultado observado (sin efecto)" \
                        "$(grep -qiE "$pat_none" "$PROTO_DOC" && echo 0 || echo 1)" ;;
        *)          check "[$id] $desc: resultado incoherente, no puede estar documentado" 1 ;;
    esac
}

# Lanza el daemon con capacidad suficiente para la ráfaga y TCP en loopback.
start_daemon --max-current 3 --queue-cap 60 \
    --tcp-enabled true --tcp-host "$TCP_HOST" --tcp-port "$TCP_PORT"
i=0; while ! timeout 2 bash -c "exec 3<>/dev/tcp/$TCP_HOST/$TCP_PORT" 2>/dev/null && [[ $i -lt 10 ]]; do sleep 1; i=$((i + 1)); done
require_daemon_config "max_current=3" "queue_cap=60" "tcp_enabled=true" "tcp_host=$TCP_HOST" "tcp_port=$TCP_PORT"

# ══ A. Desconexión antes de enviar datos (RF-22, RF-28) ══════════════════════
echo "" | tee -a "$LOG"
echo "[A] Desconexión antes de enviar" | tee -a "$LOG"

: > "$PAYLOADS/empty.bin"
abort a-unix unix "$PAYLOADS/empty.bin"
abort a-tcp  tcp  "$PAYLOADS/empty.bin"
abort a-rst  tcp  "$PAYLOADS/empty.bin" --rst
sleep 1
check "[A1] Conexiones cerradas sin enviar nada (Unix, TCP, TCP con RST): el servicio sigue activo" \
    "$(service_alive && echo 0 || echo 1)"
check "[A2] No se creó ningún trabajo (estado vacío o sin cambios)" \
    "$([[ "$(STATUS_ALL | grep -c '^Job #' || true)" -eq 0 ]] && echo 0 || echo 1)"

# ══ B. Mensaje incompleto: a medias y completo sin salto de línea (RF-28) ════
echo "" | tee -a "$LOG"
echo "[B] Mensaje incompleto" | tee -a "$LOG"

# B1: mitad del mensaje (JSON truncado).
write_msg "$PAYLOADS/b1.bin" "echo tc019_b1_mitad" nonl
HALF=$(( $(wc -c < "$PAYLOADS/b1.bin") / 2 ))
abort b1-unix unix "$PAYLOADS/b1.bin" --partial "$HALF"
abort b1-tcp  tcp  "$PAYLOADS/b1.bin" --partial "$HALF"
sleep 1
check "[B1] Un JSON truncado a la mitad no crea ningún trabajo" \
    "$([[ "$(count_marker tc019_b1_mitad)" -eq 0 ]] && echo 0 || echo 1)"
check "[B1] El servicio sigue activo tras los mensajes truncados" \
    "$(service_alive && echo 0 || echo 1)"

# B2: mensaje JSON completo y válido, pero SIN salto de línea final.
write_msg "$PAYLOADS/b2.bin" "echo tc019_b2_sin_nl" nonl
abort b2-unix unix "$PAYLOADS/b2.bin"
sleep 1
settle tc019_b2_sin_nl
outcome B2 tc019_b2_sin_nl "Mensaje completo sin salto de línea final"
documented B2 "$OUTCOME_RESULT" \
    'sin (el )?salto de l[ií]nea.*(procesa|acepta)|(procesa|acepta).*sin (el )?salto de l[ií]nea|EOF.*(procesa|acepta)' \
    'incompleto.*(descarta|sin efecto)|(descarta|sin efecto).*incompleto|sin salto de l[ií]nea.*(descarta|sin efecto)' \
    "Mensaje completo sin \\n"
check "[B2] El daemon registró el mensaje incompleto en daemon.log (RF-28: queda constancia)" \
    "$(sed 's/\x1b\[[0-9;]*m//g' "$RUN_DIR/daemon.log" | grep -qiE 'incompleto|sin salto de l' && echo 0 || echo 1)"

# ══ C. Mensaje completo y desconexión antes de leer la respuesta (RF-28) ═════
echo "" | tee -a "$LOG"
echo "[C] Desconexión tras enviar, sin leer la respuesta" | tee -a "$LOG"

write_msg "$PAYLOADS/c-unix.bin" "echo tc019_c_unix"
write_msg "$PAYLOADS/c-tcp.bin"  "echo tc019_c_tcp"
write_msg "$PAYLOADS/c-rst.bin"  "echo tc019_c_rst"
abort c-unix unix "$PAYLOADS/c-unix.bin"
abort c-tcp  tcp  "$PAYLOADS/c-tcp.bin"
abort c-rst  tcp  "$PAYLOADS/c-rst.bin" --rst
sleep 2
for m in unix tcp rst; do settle "tc019_c_$m"; done
for m in unix tcp rst; do
    n="$(count_marker "tc019_c_$m")"
    echo "C-$m marcador=tc019_c_$m trabajos=$n" >> "$RUN_DIR/outcomes.txt"
    check "[C1] Mensaje completo enviado por $m y cierre sin leer: el trabajo existe exactamente una vez (observado: $n)" \
        "$([[ "$n" -eq 1 ]] && echo 0 || echo 1)"
done
C_LINES="$(STATUS_ALL | grep 'tc019_c_' || true)"
echo "$C_LINES" > "$RUN_DIR/c-jobs.txt"
check "[C2] Los trabajos aceptados tienen un estado válido y, al terminar, son Succeeded" \
    "$([[ "$(grep -cE '\[Succeeded' <<< "$C_LINES" || true)" -eq 3 ]] && echo 0 || echo 1)"
check "[C3] El servicio sigue activo" "$(service_alive && echo 0 || echo 1)"

# ══ D. Desconexión con un trabajo en ejecución (RF-22, RF-28) ════════════════
echo "" | tee -a "$LOG"
echo "[D] Desconexión con un trabajo en ejecución" | tee -a "$LOG"

OUT_LONG="$(client sleep "$LONG_SLEEP" 2>&1)"
LONG_ID="$(job_id "$OUT_LONG")"
wait_job_state "${LONG_ID:-0}" "Running" 10 || true
echo "$(client status "${LONG_ID:-0}" 2>&1)" > "$RUN_DIR/long-before.txt"
check "[D0] El trabajo de larga duración está en ejecución (#${LONG_ID:-?})" \
    "$(grep -q 'Running' "$RUN_DIR/long-before.txt" && echo 0 || echo 1)"

# Clientes que consultan y se van sin leer.
printf '%s\n' "$(msg "status ${LONG_ID:-0}")" > "$PAYLOADS/d-status.bin"
abort d-status-unix unix "$PAYLOADS/d-status.bin"
abort d-status-tcp  tcp  "$PAYLOADS/d-status.bin" --rst
sleep 1
client status "${LONG_ID:-0}" > "$RUN_DIR/long-after-status.txt" 2>&1
check "[D1] Tras desconexiones durante 'status', el trabajo sigue en ejecución sin alteración" \
    "$(grep -q 'Running' "$RUN_DIR/long-after-status.txt" && echo 0 || echo 1)"

if command -v pgrep &>/dev/null; then
    check "[D2] El proceso hijo (sleep $LONG_SLEEP) sigue vivo tras las desconexiones" \
        "$(pgrep -f "sleep $LONG_SLEEP" >/dev/null && echo 0 || echo 1)"
else
    block "[D2] 'pgrep' no disponible; no se puede comprobar el proceso hijo"
fi

# Un cliente pide cancelar y se desconecta sin leer: la cancelación ya aceptada se aplica.
printf '%s\n' "$(msg "cancel ${LONG_ID:-0}")" > "$PAYLOADS/d-cancel.bin"
abort d-cancel unix "$PAYLOADS/d-cancel.bin"
wait_job_state "${LONG_ID:-0}" "Canceled" 15 || true
client status "${LONG_ID:-0}" > "$RUN_DIR/long-after-cancel.txt" 2>&1
check "[D3] 'cancel' enviado y cliente desconectado sin leer: el trabajo queda en un único estado final coherente (Canceled)" \
    "$(grep -qE '\[Canceled' "$RUN_DIR/long-after-cancel.txt" && echo 0 || echo 1)"
if command -v pgrep &>/dev/null; then
    sleep 1
    check "[D4] Tras la cancelación no queda el proceso hijo (sleep $LONG_SLEEP)" \
        "$(pgrep -f "sleep $LONG_SLEEP" >/dev/null && echo 1 || echo 0)"
fi
# Cancelar de nuevo no cambia el estado final (idempotencia observable).
client cancel "${LONG_ID:-0}" > "$RUN_DIR/long-cancel-again.txt" 2>&1 || true
client status "${LONG_ID:-0}" > "$RUN_DIR/long-final.txt" 2>&1
check "[D5] El estado final sigue siendo Canceled tras repetir la cancelación" \
    "$(grep -qE '\[Canceled' "$RUN_DIR/long-final.txt" && echo 0 || echo 1)"

# ══ E. Ráfaga de solicitudes interrumpidas (RF-22, RF-28) ════════════════════
echo "" | tee -a "$LOG"
echo "[E] Ráfaga de $BURST_N solicitudes interrumpidas" | tee -a "$LOG"

for n in $(seq 1 "$BURST_N"); do
    write_msg "$PAYLOADS/e-$n.bin" "echo tc019_e_$n"
    if (( n % 3 == 0 )); then
        abort "e-$n" tcp "$PAYLOADS/e-$n.bin" --rst
    elif (( n % 3 == 1 )); then
        abort "e-$n" tcp "$PAYLOADS/e-$n.bin"
    else
        abort "e-$n" unix "$PAYLOADS/e-$n.bin"
    fi
done
sleep 2
settle tc019_e_
E_COUNT="$(count_marker tc019_e_)"
E_DISTINCT="$(STATUS_ALL | grep -oE 'tc019_e_[0-9]+' | sort -u | wc -l)"
echo "E: enviadas=$BURST_N trabajos=$E_COUNT distintos=$E_DISTINCT" >> "$RUN_DIR/outcomes.txt"
check "[E1] Cada solicitud completa interrumpida produce exactamente un trabajo (enviadas: $BURST_N, trabajos: $E_COUNT, distintos: $E_DISTINCT)" \
    "$([[ "$E_COUNT" -eq "$BURST_N" && "$E_DISTINCT" -eq "$BURST_N" ]] && echo 0 || echo 1)"

ALL_IDS="$(STATUS_ALL | grep -oE '^Job #[0-9]+' | grep -oE '[0-9]+' | sort -n)"
echo "$ALL_IDS" > "$RUN_DIR/all-ids.txt"
check "[E2] Los IDs de trabajo no se repiten (únicos: $(sort -u <<< "$ALL_IDS" | wc -l), totales: $(wc -l <<< "$ALL_IDS"))" \
    "$([[ "$(sort -u <<< "$ALL_IDS" | wc -l)" -eq "$(wc -l <<< "$ALL_IDS")" ]] && echo 0 || echo 1)"

BAD_STATE="$(STATUS_ALL | grep '^Job #' | grep -vcE "$VALID_STATE" || true)"
check "[E3] Todos los trabajos listados tienen un estado válido (con estado no válido: $BAD_STATE)" \
    "$([[ "$BAD_STATE" -eq 0 ]] && echo 0 || echo 1)"
N_ACTIVE="$(STATUS_ALL | grep -cE '\[(Queued|Running)' || true)"
check "[E4] No quedan trabajos atascados en Queued/Running tras la ráfaga (activos: $N_ACTIVE)" \
    "$([[ "$N_ACTIVE" -eq 0 ]] && echo 0 || echo 1)"

# ══ F. Recuperación del servicio (RF-22) ═════════════════════════════════════
echo "" | tee -a "$LOG"
echo "[F] Recuperación" | tee -a "$LOG"

check "[F1] El servicio sigue activo al terminar todas las desconexiones" \
    "$(service_alive && echo 0 || echo 1)"
OUT_FINAL="$(client echo tc019_final 2>&1)"
FINAL_ID="$(job_id "$OUT_FINAL")"
echo "$OUT_FINAL" > "$RUN_DIR/final-echo.txt"
wait_job_state "${FINAL_ID:-0}" "Succeeded" 10 || true
check "[F2] Se acepta y completa un trabajo nuevo (id: ${FINAL_ID:-ninguno})" \
    "$([[ -n "$FINAL_ID" ]] && client status "$FINAL_ID" 2>&1 | grep -q 'Succeeded' && echo 0 || echo 1)"
if [[ -n "$FINAL_ID" && -s "$RUN_DIR/all-ids.txt" ]]; then
    MAX_PREV="$(tail -1 "$RUN_DIR/all-ids.txt")"
    check "[F3] El nuevo ID ($FINAL_ID) es posterior a los anteriores (máx. previo: $MAX_PREV): no se reutilizan IDs" \
        "$([[ "$FINAL_ID" -gt "$MAX_PREV" ]] && echo 0 || echo 1)"
fi

# Sin pánicos ni errores de escritura en el log del daemon.
sed 's/\x1b\[[0-9;]*m//g' "$RUN_DIR/daemon.log" > "$RUN_DIR/daemon-clean.log"
check "[F4] daemon.log no contiene 'panicked' (el servicio no entró en pánico por una desconexión)" \
    "$(grep -qi 'panicked' "$RUN_DIR/daemon-clean.log" && echo 1 || echo 0)"
N_LOGGED="$(grep -ciE 'desconectado|Error al escribir en el socket|Broken pipe|incompleto' "$RUN_DIR/daemon-clean.log" || true)"
check "[F5] El daemon dejó constancia de las desconexiones en daemon.log (entradas: $N_LOGGED)" \
    "$([[ "$N_LOGGED" -ge 1 ]] && echo 0 || echo 1)"

if command -v ss &>/dev/null; then
    ss -tn state close-wait "( sport = :$TCP_PORT )" 2>/dev/null | tail -n +2 > "$RUN_DIR/close-wait.txt" || true
    check "[F6] No quedan conexiones TCP en CLOSE-WAIT en el puerto $TCP_PORT (fuga de sockets: $(wc -l < "$RUN_DIR/close-wait.txt"))" \
        "$([[ "$(wc -l < "$RUN_DIR/close-wait.txt")" -eq 0 ]] && echo 0 || echo 1)"
else
    block "[F6] 'ss' no disponible; no se pudo comprobar la fuga de sockets"
fi

finish_run
