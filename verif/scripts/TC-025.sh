#!/bin/bash
# verif/scripts/TC-025.sh
#
# TC-025 — Concurrencia multi-cliente y saturación remotas
#
# Prerrequisito: cargo build (desde la raíz del repositorio) y python3.
#
# Uso:
#   bash verif/scripts/TC-025.sh
#   SPEEDYG_TC025_TCP_HOST=192.168.1.10 bash verif/scripts/TC-025.sh   # modo lan
#
# Códigos de salida: 0 = PASS, 1 = FAIL, 3 = BLOCKED.
#
# Requisitos evaluados:
#   - RF-05 / RNF-07: no se superan max_current procesos en ejecución.
#   - RF-25:          la cola llena rechaza explícitamente sin perder trabajos.
#   - RNF-27:         estados consistentes bajo concurrencia.
#   - RNF-29:         rechazo explícito al exceder cola y límite de clientes.
#   - RNF-33:         sin sockets, descriptores ni procesos residuales.
#
# Transporte: el cliente `speedyg` solo usa el socket Unix. Los clientes TCP se
# emulan con verif/scripts/lib/net_probe.py (mismo sobre JSON que el cliente:
# {"version":"<M>.<m>","command":"<cmd>"}\n).
#
# Resultados en:
#   verif/results/TC-025/<AAAAMMDD-HHMMSS-PID>/

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

PROBE_PY="$SCRIPT_DIR/lib/net_probe.py"
HOLD_PY="$SCRIPT_DIR/lib/net_hold.py"

MAX_CURRENT=3
QUEUE_CAP=6
MAX_CLIENTS=10
JOB_CMD=(sleep 3025)
JOB_PATTERN="sleep 3025"
SAMPLE_INTERVAL=0.1
MIN_SAMPLES=20          # evidencia mínima para el análisis de RNF-07 / RNF-27
REJECT_MAX_MS=3000      # tiempo máximo de respuesta de un rechazo
CONCURRENT_MAX_MS=10000 # tiempo máximo de un envío concurrente aceptado
FD_TOLERANCE=10
SETTLE_SECS=15
SIGTERM_WAIT_SECS=10

# ── Modo de transporte remoto ────────────────────────────────────────────────
TCP_HOST="${SPEEDYG_TC025_TCP_HOST:-127.0.0.1}"
if [[ "$TCP_HOST" == "127.0.0.1" ]]; then
    REMOTE_MODE="loopback"
else
    REMOTE_MODE="lan"
fi

setup_run_env "TC-025"

if ! command -v python3 &>/dev/null; then
    block "python3 no disponible; no se pueden emular clientes TCP"
    finish_run
fi
HAS_PGREP=0; command -v pgrep &>/dev/null && HAS_PGREP=1
HAS_PROC=0;  [[ -d /proc ]] && HAS_PROC=1
[[ $HAS_PGREP -eq 0 ]] && block "pgrep no disponible; comprobaciones de procesos BLOCKED"
[[ $HAS_PROC  -eq 0 ]] && block "/proc no disponible; comprobaciones de FDs BLOCKED"

# Versión del protocolo (la misma que adjunta el cliente oficial).
P_MAJ=$(sed -nE 's/^pub const SERVER_MAJOR: u16 = ([0-9]+);.*/\1/p' "$REPO_ROOT/src/protocol.rs")
P_MIN=$(sed -nE 's/^pub const SERVER_MINOR: u16 = ([0-9]+);.*/\1/p' "$REPO_ROOT/src/protocol.rs")
if [[ -z "$P_MAJ" || -z "$P_MIN" ]]; then
    block "no se pudo leer la versión del protocolo de src/protocol.rs"
    finish_run
fi
PROTO_VER="$P_MAJ.$P_MIN"

TCP_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("'"$TCP_HOST"'",0)); print(s.getsockname()[1])' 2>/dev/null)
if [[ -z "$TCP_PORT" ]]; then
    block "no se pudo reservar un puerto TCP en $TCP_HOST"
    finish_run
fi
TCP_ADDR="$TCP_HOST:$TCP_PORT"

{
    echo "remote_mode=$REMOTE_MODE"
    echo "tcp_addr=$TCP_ADDR"
    echo "protocol_version=$PROTO_VER"
    echo "max_concurrent_clients=$MAX_CLIENTS"
    echo "pgrep=$HAS_PGREP"
    echo "proc_fs=$HAS_PROC"
} >> "$RUN_DIR/environment.txt"

PARTS="$RUN_DIR/parts"
HOLD_DIR="$RUN_DIR/hold"
mkdir -p "$PARTS" "$HOLD_DIR"

STATUS_SAMPLES="$RUN_DIR/status-samples.log"
PROC_SAMPLES="$RUN_DIR/proc-samples.log"
SAMPLING_FLAG="$RUN_DIR/.sampling"
SAMPLER_PID=""
HOLD_PID=""
: > "$STATUS_SAMPLES"
: > "$PROC_SAMPLES"

# Sustituye al _cleanup de common.sh para detener también muestreador y sonda.
_cleanup() {
    rm -f "$SAMPLING_FLAG" 2>/dev/null || true
    [[ -n "$SAMPLER_PID" ]] && kill "$SAMPLER_PID" 2>/dev/null || true
    [[ -n "$HOLD_PID"    ]] && kill "$HOLD_PID"    2>/dev/null || true
    stop_daemon
    rm -f  "$SOCKET"   2>/dev/null || true
    rm -rf "$DATA_DIR" 2>/dev/null || true
}

# ── Helpers ──────────────────────────────────────────────────────────────────
now_ms() { date +%s%3N; }

# tcp_cmd <comando...> — envía un comando por TCP y escribe la respuesta.
tcp_cmd() {
    local payload
    payload=$(mktemp)
    printf '{"version":"%s","command":"%s"}\n' "$PROTO_VER" "$*" > "$payload"
    python3 "$PROBE_PY" --tcp "$TCP_ADDR" --payload-file "$payload" --eof --idle 3 2>/dev/null
    local rc=$?
    rm -f "$payload"
    return $rc
}

# send <unix|tcp> <comando...>
send() {
    local tr="$1"; shift
    if [[ "$tr" == "tcp" ]]; then tcp_cmd "$@"; else client "$@" 2>&1; fi
}

status_pairs() {   # imprime "id:Estado" ordenado por id
    client status 2>&1 \
        | sed -nE 's/^Job #([0-9]+): .*\[([A-Za-z]+)(\([-0-9]+\))?\].*$/\1:\2/p' \
        | sort -t: -k1,1n
}

count_state() {    # count_state <Estado> <pares>
    local n
    n=$(grep -c ":$1\$" <<< "$2") || n=0
    echo "$n"
}

ids_in_state() {   # ids_in_state <Estado> <pares>
    grep ":$1\$" <<< "$2" | cut -d: -f1
}

# wait_counts <running> <queued> <secs> — espera a que status muestre esos conteos.
wait_counts() {
    local want_r="$1" want_q="$2" secs="$3" i=0 pairs
    while [[ $i -lt $((secs * 5)) ]]; do
        pairs=$(status_pairs)
        if [[ "$(count_state Running "$pairs")" -eq "$want_r" && "$(count_state Queued "$pairs")" -eq "$want_q" ]]; then
            return 0
        fi
        sleep 0.2
        i=$((i + 1))
    done
    return 1
}

proc_count() { pgrep -fx "$JOB_PATTERN" 2>/dev/null | wc -l; }

wait_tcp() {   # wait_tcp <secs>
    local i=0
    while [[ $i -lt $(($1 * 5)) ]]; do
        timeout 2 bash -c "exec 3<>/dev/tcp/$TCP_HOST/$TCP_PORT" 2>/dev/null && return 0
        sleep 0.2
        i=$((i + 1))
    done
    return 1
}

measure_fds() { count_open_fds; }

check_fds_delta() {
    local label="$1" base="$2" current="$3"
    if [[ "$base" == "n/a" || "$current" == "n/a" ]]; then
        block "[$label] /proc no disponible; verificación de FDs BLOCKED"
        return
    fi
    local delta=$(( current - base ))
    local abs=$(( delta < 0 ? -delta : delta ))
    check "[$label] Variación de FDs ≤ $FD_TOLERANCE respecto a la línea base (base=$base actual=$current delta=$delta)" \
        "$([[ $abs -le $FD_TOLERANCE ]] && echo 0 || echo 1)"
}

sampler() {
    set +e
    while [[ -f "$SAMPLING_FLAG" ]]; do
        local ts out states
        ts=$(date +%s.%N)
        out=$(client status 2>&1)
        states=$(echo "$out" \
            | sed -nE 's/^Job #([0-9]+): .*\[([A-Za-z]+)(\([-0-9]+\))?\].*$/\1:\2/p' \
            | sort -t: -k1,1n | paste -sd, -)
        echo "$ts states=$states" >> "$STATUS_SAMPLES"
        if [[ $HAS_PGREP -eq 1 ]]; then
            echo "$ts $(proc_count)" >> "$PROC_SAMPLES"
        fi
        sleep "$SAMPLE_INTERVAL"
    done
}

# ── Inicio del daemon ────────────────────────────────────────────────────────
DAEMON_FLAGS=(--max-current "$MAX_CURRENT" --queue-cap "$QUEUE_CAP"
              --max-concurrent-clients "$MAX_CLIENTS"
              --tcp-enabled true --tcp-host "$TCP_HOST" --tcp-port "$TCP_PORT")
if [[ "$REMOTE_MODE" == "lan" ]]; then
    ALLOW="$TCP_HOST${SPEEDYG_TC025_ALLOWLIST:+,$SPEEDYG_TC025_ALLOWLIST}"
    DAEMON_FLAGS+=(--tcp-allowlist "$ALLOW")
    echo "tcp_allowlist=$ALLOW" >> "$RUN_DIR/environment.txt"
fi

start_daemon "${DAEMON_FLAGS[@]}"

# max_concurrent_clients aún puede no figurar en "Configuración cargada".
if [[ -n "$(daemon_config_value max_concurrent_clients)" ]]; then
    require_daemon_config "max_current=$MAX_CURRENT" "queue_cap=$QUEUE_CAP" "max_concurrent_clients=$MAX_CLIENTS"
else
    require_daemon_config "max_current=$MAX_CURRENT" "queue_cap=$QUEUE_CAP"
    echo "[INFO] El daemon no registra max_concurrent_clients; se verifica indirectamente en la Fase 4." | tee -a "$LOG"
fi

wait_tcp 5
check "El listener TCP responde en $TCP_ADDR ($REMOTE_MODE)" "$?"

FDS_BASELINE=$(measure_fds)
echo "fds_baseline=$FDS_BASELINE" > "$RUN_DIR/fds-baseline.txt"
echo "[INFO] FDs en línea base: $FDS_BASELINE" | tee -a "$LOG"

touch "$SAMPLING_FLAG"
sampler &
SAMPLER_PID=$!

# ═══════════════════════════════════════════════════════════════════════════════
# FASE 1 — 6 clientes concurrentes (3 Unix + 3 TCP) envían y consultan
# ═══════════════════════════════════════════════════════════════════════════════
echo "" | tee -a "$LOG"
echo "[FASE 1] 6 clientes concurrentes (3 Unix, 3 TCP): enviar y consultar" | tee -a "$LOG"

p1_worker() {
    local i="$1" tr="$2" t0 t1 out id st sok=0
    t0=$(now_ms); out=$(send "$tr" "${JOB_CMD[@]}"); t1=$(now_ms)
    id=$(grep -oE 'Job #[0-9]+ encolado' <<< "$out" | grep -oE '[0-9]+' | head -1)
    st=""
    if [[ -n "$id" ]]; then
        st=$(send "$tr" status "$id")
        grep -q "Job #$id" <<< "$st" && sok=1
    fi
    {
        echo "C$i transporte=$tr ms=$((t1 - t0)) id=${id:-none} status_ok=$sok"
        echo "  respuesta: $(tr '\n' ' ' <<< "$out")"
        echo "  status:    $(tr '\n' ' ' <<< "$st")"
    } > "$PARTS/p1-$i"
}

P1_PIDS=()
i=0
for tr in unix unix unix tcp tcp tcp; do
    i=$((i + 1))
    p1_worker "$i" "$tr" &
    P1_PIDS+=("$!")
done
for p in "${P1_PIDS[@]}"; do wait "$p" 2>/dev/null || true; done
cat "$PARTS"/p1-* > "$RUN_DIR/submit-concurrent.txt"
cat "$RUN_DIR/submit-concurrent.txt" >> "$LOG"

P1_IDS=$(grep -ohE ' id=[0-9]+' "$PARTS"/p1-* | grep -oE '[0-9]+' | sort -n | paste -sd' ' -)
P1_UNIQ=$(tr ' ' '\n' <<< "$P1_IDS" | grep -c . || true)
P1_STATUS_OK=$(grep -c 'status_ok=1' "$RUN_DIR/submit-concurrent.txt" || true)
P1_SLOW=0
for ms in $(grep -ohE ' ms=[0-9]+' "$PARTS"/p1-* | grep -oE '[0-9]+'); do
    [[ "$ms" -ge "$CONCURRENT_MAX_MS" ]] && P1_SLOW=$((P1_SLOW + 1))
done

check "[F1] Los 6 envíos concurrentes (3 Unix, 3 TCP) fueron aceptados con IDs 1..6 (obtenidos: $P1_IDS)" \
    "$([[ "$P1_UNIQ" -eq 6 && "$P1_IDS" == "1 2 3 4 5 6" ]] && echo 0 || echo 1)"
check "[F1] Cada cliente recibió un status coherente con su trabajo (coherentes: $P1_STATUS_OK/6)" \
    "$([[ "$P1_STATUS_OK" -eq 6 ]] && echo 0 || echo 1)"
check "[F1] Ningún envío concurrente tardó ${CONCURRENT_MAX_MS} ms o más (lentos: $P1_SLOW)" \
    "$([[ "$P1_SLOW" -eq 0 ]] && echo 0 || echo 1)"

wait_counts "$MAX_CURRENT" 3 "$SETTLE_SECS"
check "[F1] Tras los 6 envíos hay $MAX_CURRENT Running y 3 Queued" "$?"
client status > "$RUN_DIR/status-after-phase1.txt" 2>&1

# ═══════════════════════════════════════════════════════════════════════════════
# FASE 2 — Cola llena con clientes concurrentes
# ═══════════════════════════════════════════════════════════════════════════════
echo "" | tee -a "$LOG"
echo "[FASE 2] Llenar la cola y rechazar 4 clientes concurrentes (2 Unix, 2 TCP)" | tee -a "$LOG"

: > "$RUN_DIR/submit-fill.txt"
FILL_IDS=""
for n in 1 2 3; do
    out=$(client "${JOB_CMD[@]}" 2>&1)
    echo "F$n: ${JOB_CMD[*]} -> $out" >> "$RUN_DIR/submit-fill.txt"
    id=$(grep -oE 'Job #[0-9]+ encolado' <<< "$out" | grep -oE '[0-9]+' | head -1)
    FILL_IDS="$FILL_IDS $id"
done
FILL_IDS=$(echo $FILL_IDS)
check "[F2] Los 3 envíos de llenado fueron aceptados con IDs 7 8 9 (obtenidos: $FILL_IDS)" \
    "$([[ "$FILL_IDS" == "7 8 9" ]] && echo 0 || echo 1)"

wait_counts "$MAX_CURRENT" "$QUEUE_CAP" "$SETTLE_SECS"
check "[F2] Antes del rechazo hay $MAX_CURRENT Running y $QUEUE_CAP Queued (cola llena)" "$?"
client status > "$RUN_DIR/status-before-reject.txt" 2>&1
BEFORE_PAIRS=$(status_pairs)

rej_worker() {
    local i="$1" tr="$2" t0 t1 out
    t0=$(now_ms); out=$(send "$tr" "${JOB_CMD[@]}"); t1=$(now_ms)
    echo "$tr" > "$PARTS/rej-$i.tr"
    echo "$((t1 - t0))" > "$PARTS/rej-$i.ms"
    printf '%s\n' "$out" > "$PARTS/rej-$i.resp"
}

REJ_PIDS=()
i=0
for tr in unix tcp unix tcp; do
    i=$((i + 1))
    rej_worker "$i" "$tr" &
    REJ_PIDS+=("$!")
done
for p in "${REJ_PIDS[@]}"; do wait "$p" 2>/dev/null || true; done

: > "$RUN_DIR/rejected-queue.txt"
R_NOT_ACCEPTED=0; R_OP=0; R_CAUSE=0; R_ACTION=0; R_FAST=0
for i in 1 2 3 4; do
    resp=$(cat "$PARTS/rej-$i.resp"); ms=$(cat "$PARTS/rej-$i.ms"); tr=$(cat "$PARTS/rej-$i.tr")
    {
        echo "R$i transporte=$tr ms=$ms"
        echo "  respuesta: $(tr '\n' ' ' <<< "$resp")"
    } >> "$RUN_DIR/rejected-queue.txt"
    grep -q 'encolado correctamente' <<< "$resp" || R_NOT_ACCEPTED=$((R_NOT_ACCEPTED + 1))
    grep -qiE 'sleep' <<< "$resp" && R_OP=$((R_OP + 1))
    grep -qiE "llena.*$QUEUE_CAP|$QUEUE_CAP.*llena" <<< "$resp" && R_CAUSE=$((R_CAUSE + 1))
    grep -qiE 'espera|reintent|intenta|libere' <<< "$resp" && R_ACTION=$((R_ACTION + 1))
    [[ "$ms" -lt "$REJECT_MAX_MS" ]] && R_FAST=$((R_FAST + 1))
done
cat "$RUN_DIR/rejected-queue.txt" >> "$LOG"

check "[F2] Los 4 envíos concurrentes con la cola llena fueron rechazados (rechazados: $R_NOT_ACCEPTED/4)" \
    "$([[ "$R_NOT_ACCEPTED" -eq 4 ]] && echo 0 || echo 1)"
check "[F2] RNF-21: los 4 mensajes indican la operación (sleep) (ok: $R_OP/4)" \
    "$([[ "$R_OP" -eq 4 ]] && echo 0 || echo 1)"
check "[F2] RNF-21: los 4 mensajes indican la causa (cola llena, capacidad $QUEUE_CAP) (ok: $R_CAUSE/4)" \
    "$([[ "$R_CAUSE" -eq 4 ]] && echo 0 || echo 1)"
check "[F2] RNF-21: los 4 mensajes sugieren una acción (ok: $R_ACTION/4)" \
    "$([[ "$R_ACTION" -eq 4 ]] && echo 0 || echo 1)"
check "[F2] Los 4 rechazos llegaron en menos de ${REJECT_MAX_MS} ms (rápidos: $R_FAST/4)" \
    "$([[ "$R_FAST" -eq 4 ]] && echo 0 || echo 1)"

client status > "$RUN_DIR/status-after-reject.txt" 2>&1
AFTER_PAIRS=$(status_pairs)
N_AFTER=$(grep -c . <<< "$AFTER_PAIRS" || true)
check "[F2] Los 9 trabajos aceptados siguen en status con los mismos estados; los rechazados no aparecen (listados: $N_AFTER)" \
    "$([[ "$N_AFTER" -eq 9 && "$BEFORE_PAIRS" == "$AFTER_PAIRS" ]] && echo 0 || echo 1)"
H2=$(client health 2>&1)
check "[F2] El daemon responde health tras los rechazos" "$(health_is_ok "$H2" && echo 0 || echo 1)"

# ═══════════════════════════════════════════════════════════════════════════════
# FASE 3 — 5 cancelaciones concurrentes (3 Unix + 2 TCP)
# ═══════════════════════════════════════════════════════════════════════════════
echo "" | tee -a "$LOG"
echo "[FASE 3] 5 cancelaciones concurrentes (2 Running + 3 Queued)" | tee -a "$LOG"

RUN_LIST=($(ids_in_state Running "$AFTER_PAIRS" | head -2))
QUE_LIST=($(ids_in_state Queued  "$AFTER_PAIRS" | head -3))
CANCEL_IDS=("${RUN_LIST[@]}" "${QUE_LIST[@]}")
check "[F3] Se eligieron 2 trabajos Running y 3 Queued para cancelar (elegidos: ${CANCEL_IDS[*]})" \
    "$([[ ${#RUN_LIST[@]} -eq 2 && ${#QUE_LIST[@]} -eq 3 ]] && echo 0 || echo 1)"

cancel_worker() {
    local i="$1" tr="$2" id="$3" out
    out=$(send "$tr" cancel "$id")
    {
        echo "X$i transporte=$tr id=$id"
        echo "  respuesta: $(tr '\n' ' ' <<< "$out")"
    } > "$PARTS/cancel-$i"
}

T_CANCEL_START=$(date +%s.%N)
CANCEL_PIDS=()
i=0
for tr in unix tcp unix tcp unix; do
    id="${CANCEL_IDS[$i]:-0}"
    i=$((i + 1))
    cancel_worker "$i" "$tr" "$id" &
    CANCEL_PIDS+=("$!")
done
for p in "${CANCEL_PIDS[@]}"; do wait "$p" 2>/dev/null || true; done
cat "$PARTS"/cancel-* > "$RUN_DIR/cancel-concurrent.txt"
cat "$RUN_DIR/cancel-concurrent.txt" >> "$LOG"

C_OK=0
for id in "${CANCEL_IDS[@]}"; do
    grep -q "Job #$id cancelado correctamente" "$RUN_DIR/cancel-concurrent.txt" && C_OK=$((C_OK + 1))
done
check "[F3] Las 5 cancelaciones concurrentes respondieron 'cancelado correctamente' (ok: $C_OK/5)" \
    "$([[ "$C_OK" -eq 5 ]] && echo 0 || echo 1)"

wait_counts "$MAX_CURRENT" 1 "$SETTLE_SECS"
check "[F3] Los Queued sobrantes pasan a Running hasta ocupar los $MAX_CURRENT cupos (1 Queued restante)" "$?"
sleep 1
T_SETTLED=$(date +%s.%N)
client status > "$RUN_DIR/status-after-cancel.txt" 2>&1
PAIRS_F3=$(status_pairs)

CANC_NOW=0
for id in "${CANCEL_IDS[@]}"; do
    grep -qx "$id:Canceled" <<< "$PAIRS_F3" && CANC_NOW=$((CANC_NOW + 1))
done
check "[F3] Los 5 trabajos cancelados están en Canceled (ok: $CANC_NOW/5)" \
    "$([[ "$CANC_NOW" -eq 5 ]] && echo 0 || echo 1)"

# Garantizar un mínimo de muestras aunque el daemon sea rápido (máx. ~20 s).
i=0
while [[ "$(grep -c 'states=' "$STATUS_SAMPLES" 2>/dev/null || true)" -lt "$MIN_SAMPLES" && $i -lt 100 ]]; do
    sleep 0.2
    i=$((i + 1))
done

# Detener el muestreo y analizar
rm -f "$SAMPLING_FLAG"
wait "$SAMPLER_PID" 2>/dev/null || true
SAMPLER_PID=""

# ── Análisis de muestras: RF-05 / RNF-07 y RNF-27 ────────────────────────────
echo "" | tee -a "$LOG"
echo "[ANÁLISIS] Concurrencia máxima y secuencias de estado" | tee -a "$LOG"

awk '
function rank(s) { return (s == "Queued") ? 0 : (s == "Running") ? 1 : 2 }
{
    s = ""
    for (i = 1; i <= NF; i++) if ($i ~ /^states=/) s = substr($i, 8)
    n = split(s, p, ","); run = 0
    for (k = 1; k <= n; k++) {
        if (p[k] == "") continue
        split(p[k], kv, ":"); id = kv[1] + 0; st = kv[2]
        if (st == "Running") run++
        if (!(id in last)) { last[id] = st; seq[id] = st; continue }
        if (st != last[id]) {
            if (rank(last[id]) == 2 || rank(st) < rank(last[id]))
                bad[id] = bad[id] " " last[id] "->" st "@muestra" NR
            seq[id] = seq[id] ">" st; last[id] = st
        }
    }
    if (run > maxrun) maxrun = run
}
END {
    for (id in seq) printf "JOB %d %s |%s\n", id, seq[id], bad[id]
    printf "MAXRUN %d\n", maxrun + 0
}' "$STATUS_SAMPLES" | sort > "$RUN_DIR/state-sequences.txt"
cat "$RUN_DIR/state-sequences.txt" >> "$LOG"

MAX_RUN_STATUS=$(sed -nE 's/^MAXRUN ([0-9]+)$/\1/p' "$RUN_DIR/state-sequences.txt")
N_SAMPLES=$(grep -c 'states=' "$STATUS_SAMPLES" || true)
BAD_COUNT=$(grep -E '^JOB ' "$RUN_DIR/state-sequences.txt" | grep -cE '\| *[^ ]' || true)

ALL_IDS=$(printf '%s\n' $P1_IDS $FILL_IDS | sort -n | uniq)
SEQ_MISSING=0
for id in $ALL_IDS; do
    grep -qE "^JOB $id " "$RUN_DIR/state-sequences.txt" || SEQ_MISSING=$((SEQ_MISSING + 1))
done

SURV_BAD=0
for id in $ALL_IDS; do
    printf '%s\n' "${CANCEL_IDS[@]}" | grep -qx "$id" && continue
    seq=$(sed -nE "s/^JOB $id ([^ ]*) \|.*/\1/p" "$RUN_DIR/state-sequences.txt")
    grep -qE 'Canceled|Failed|Succeeded|Interrupted' <<< "$seq" && SURV_BAD=$((SURV_BAD + 1))
done

if [[ $HAS_PGREP -eq 1 ]]; then
    read -r MAX_PROC_STABLE MAX_PROC_WINDOW < <(awk -v a="$T_CANCEL_START" -v b="$T_SETTLED" '
        { if ($1 < a || $1 > b) { if ($2 > m) m = $2 } else { if ($2 > w) w = $2 } }
        END { print m + 0, w + 0 }' "$PROC_SAMPLES")
else
    MAX_PROC_STABLE="n/a"; MAX_PROC_WINDOW="n/a"
fi
{
    echo "muestras_status=$N_SAMPLES"
    echo "max_running_status=$MAX_RUN_STATUS"
    echo "max_procesos_fuera_de_ventana_de_cancelacion=$MAX_PROC_STABLE"
    echo "max_procesos_durante_cancelaciones=$MAX_PROC_WINDOW"
    echo "max_current=$MAX_CURRENT"
    echo "ventana_cancelacion=$T_CANCEL_START..$T_SETTLED"
} > "$RUN_DIR/max-concurrency.txt"
cat "$RUN_DIR/max-concurrency.txt" >> "$LOG"

check "[RNF-07] Se tomaron muestras suficientes de status (muestras: $N_SAMPLES)" \
    "$([[ "$N_SAMPLES" -ge "$MIN_SAMPLES" ]] && echo 0 || echo 1)"
check "[RNF-07] Nunca hubo más de $MAX_CURRENT trabajos Running en status (máximo: ${MAX_RUN_STATUS:-?})" \
    "$([[ "${MAX_RUN_STATUS:-99}" -le "$MAX_CURRENT" ]] && echo 0 || echo 1)"
if [[ $HAS_PGREP -eq 1 ]]; then
    check "[RNF-07] Nunca hubo más de $MAX_CURRENT procesos '$JOB_PATTERN' fuera de la ventana de cancelación (máximo: $MAX_PROC_STABLE)" \
        "$([[ "$MAX_PROC_STABLE" -le "$MAX_CURRENT" ]] && echo 0 || echo 1)"
    echo "[INFO] Durante las cancelaciones el máximo fue $MAX_PROC_WINDOW procesos (el cupo se libera antes de que muera el proceso cancelado)." | tee -a "$LOG"
fi
check "[RNF-27] Sin regresiones de estado en ningún trabajo (trabajos con regresión: $BAD_COUNT)" \
    "$([[ "$BAD_COUNT" -eq 0 ]] && echo 0 || echo 1)"
check "[RNF-27] Los 9 trabajos aceptados aparecen en las muestras (faltan: $SEQ_MISSING)" \
    "$([[ "$SEQ_MISSING" -eq 0 ]] && echo 0 || echo 1)"
check "[RNF-27] Los 4 trabajos no cancelados no llegaron a un estado terminal (con terminal: $SURV_BAD)" \
    "$([[ "$SURV_BAD" -eq 0 ]] && echo 0 || echo 1)"

# ═══════════════════════════════════════════════════════════════════════════════
# FASE 4 — Límite de clientes simultáneos (RNF-29)
# ═══════════════════════════════════════════════════════════════════════════════
echo "" | tee -a "$LOG"
echo "[FASE 4] Agotar el límite de $MAX_CLIENTS clientes y rechazar los siguientes" | tee -a "$LOG"

python3 "$HOLD_PY" --socket "$SOCKET" --tcp "$TCP_ADDR" --unix-n $((MAX_CLIENTS / 2)) \
    --tcp-n $((MAX_CLIENTS - MAX_CLIENTS / 2)) --version "$PROTO_VER" --dir "$HOLD_DIR" \
    > "$RUN_DIR/hold.out" 2> "$RUN_DIR/hold.err" &
HOLD_PID=$!

i=0
while [[ ! -s "$HOLD_DIR/ready" && $i -lt 100 ]]; do sleep 0.2; i=$((i + 1)); done
HOLD_INFO=$(cat "$HOLD_DIR/ready" 2>/dev/null || echo "sin ready")
check "[F4] Se abrieron $MAX_CLIENTS conexiones (5 Unix, 5 TCP) y todas respondieron health (${HOLD_INFO})" \
    "$([[ "$HOLD_INFO" == "held=$MAX_CLIENTS ok=$MAX_CLIENTS" ]] && echo 0 || echo 1)"

: > "$RUN_DIR/rejected-clients.txt"
t0=$(now_ms); RC_UNIX=$(client health 2>&1); t1=$(now_ms); MS_UNIX=$((t1 - t0))
t0=$(now_ms); RC_TCP=$(tcp_cmd health);      t1=$(now_ms); MS_TCP=$((t1 - t0))
{
    echo "unix ms=$MS_UNIX respuesta: $(tr '\n' ' ' <<< "$RC_UNIX")"
    echo "tcp  ms=$MS_TCP respuesta: $(tr '\n' ' ' <<< "$RC_TCP")"
} | tee -a "$RUN_DIR/rejected-clients.txt" >> "$LOG"

check "[F4] El cliente Unix número $((MAX_CLIENTS + 1)) recibe 'servidor saturado' (explícito)" \
    "$(grep -qi 'servidor saturado' <<< "$RC_UNIX" && echo 0 || echo 1)"
check "[F4] El cliente TCP adicional recibe 'servidor saturado' (explícito)" \
    "$(grep -qi 'servidor saturado' <<< "$RC_TCP" && echo 0 || echo 1)"
check "[F4] Los rechazos por límite de clientes llegaron en menos de ${REJECT_MAX_MS} ms (unix=${MS_UNIX}, tcp=${MS_TCP})" \
    "$([[ "$MS_UNIX" -lt "$REJECT_MAX_MS" && "$MS_TCP" -lt "$REJECT_MAX_MS" ]] && echo 0 || echo 1)"

touch "$HOLD_DIR/check"
i=0
while [[ ! -e "$HOLD_DIR/checked" && $i -lt 50 ]]; do sleep 0.2; i=$((i + 1)); done
cp "$HOLD_DIR/held-alive.txt" "$RUN_DIR/held-alive.txt" 2>/dev/null || echo "sin datos" > "$RUN_DIR/held-alive.txt"
cat "$RUN_DIR/held-alive.txt" >> "$LOG"
ALIVE_OK=$(grep -c 'status=active' "$RUN_DIR/held-alive.txt" || true)
check "[F4] Las conexiones ya abiertas (Unix y TCP) siguen respondiendo health durante la saturación (ok: $ALIVE_OK/2)" \
    "$([[ "$ALIVE_OK" -eq 2 ]] && echo 0 || echo 1)"

touch "$HOLD_DIR/release"
wait "$HOLD_PID" 2>/dev/null || true
HOLD_PID=""

# Recuperación: los cupos se liberan al cerrar las conexiones.
RECOVERED=1
for _ in $(seq 1 15); do
    if health_is_ok "$(client health 2>&1)"; then RECOVERED=0; break; fi
    sleep 0.2
done
check "[F4] Tras cerrar las conexiones ociosas, un nuevo cliente vuelve a ser aceptado" "$RECOVERED"

EXPECTED_ID=$(( $(printf '%s\n' $ALL_IDS | sort -n | tail -1) + 1 ))
REC_OUT=$(client echo recuperado 2>&1)
REC_TCP=$(tcp_cmd health)
{
    echo "unix: echo recuperado -> $REC_OUT"
    echo "tcp:  health -> $(tr '\n' ' ' <<< "$REC_TCP")"
    echo "id_esperado=$EXPECTED_ID"
} > "$RUN_DIR/recovery.txt"
cat "$RUN_DIR/recovery.txt" >> "$LOG"
check "[F4] 'echo recuperado' se acepta con el ID $EXPECTED_ID (los rechazos no consumieron IDs)" \
    "$(grep -q "Job #$EXPECTED_ID encolado" <<< "$REC_OUT" && echo 0 || echo 1)"
check "[F4] El transporte TCP también se recupera tras liberar los cupos" \
    "$(health_is_ok "$REC_TCP" && echo 0 || echo 1)"

# ═══════════════════════════════════════════════════════════════════════════════
# FASE 5 — Cierre y recursos (RNF-33)
# ═══════════════════════════════════════════════════════════════════════════════
echo "" | tee -a "$LOG"
echo "[FASE 5] Cancelar lo que quede y verificar liberación de recursos" | tee -a "$LOG"

for _ in 1 2 3; do
    ACTIVE=$( (ids_in_state Queued "$(status_pairs)"; ids_in_state Running "$(status_pairs)") | sort -un)
    [[ -z "$ACTIVE" ]] && break
    for id in $ACTIVE; do client cancel "$id" >/dev/null 2>&1; done
    sleep 0.5
done
wait_counts 0 0 "$SETTLE_SECS"
check "[F5] No quedan trabajos Queued ni Running tras la limpieza" "$?"

if [[ $HAS_PGREP -eq 1 ]]; then
    ORPH=""
    for _ in $(seq 1 25); do
        ORPH=$(pgrep -fx "$JOB_PATTERN" 2>/dev/null | tr '\n' ' ')
        [[ -z "${ORPH// /}" ]] && break
        sleep 0.2
    done
    echo "orphans_sleep3025=${ORPH:-ninguno}" > "$RUN_DIR/orphans-check.txt"
    check "[F5] Sin procesos residuales '$JOB_PATTERN' (PIDs: '${ORPH:-ninguno}')" \
        "$([[ -z "${ORPH// /}" ]] && echo 0 || echo 1)"
else
    echo "orphans_sleep3025=n/a" > "$RUN_DIR/orphans-check.txt"
fi

check_no_zombies

sleep 1
FDS_FINAL=$(measure_fds)
echo "fds_final=$FDS_FINAL" > "$RUN_DIR/fds-final.txt"
echo "[INFO] FDs finales: $FDS_FINAL" | tee -a "$LOG"
check_fds_delta "F5 final" "$FDS_BASELINE" "$FDS_FINAL"

SIGTERM_PID="$DAEMON_PID"
echo "[INFO] Enviando SIGTERM -> PID $SIGTERM_PID" | tee -a "$LOG"
kill "$SIGTERM_PID" 2>/dev/null || true
DAEMON_DEAD=0
for _ in $(seq 1 $SIGTERM_WAIT_SECS); do
    if ! kill -0 "$SIGTERM_PID" 2>/dev/null; then DAEMON_DEAD=1; break; fi
    sleep 1
done
DAEMON_PID=""
check "[F5] El daemon termina en máximo ${SIGTERM_WAIT_SECS}s tras SIGTERM (terminado: $DAEMON_DEAD)" \
    "$([[ $DAEMON_DEAD -eq 1 ]] && echo 0 || echo 1)"

SOCKET_GONE=0
for _ in $(seq 1 10); do
    [[ ! -S "$SOCKET" ]] && { SOCKET_GONE=1; break; }
    sleep 1
done
# Si la conexión falla, el puerto está cerrado.
TCP_CLOSED=0
timeout 2 bash -c "exec 3<>/dev/tcp/$TCP_HOST/$TCP_PORT" 2>/dev/null || TCP_CLOSED=1
{
    echo "socket_path=$SOCKET"
    echo "socket_gone=$SOCKET_GONE"
    echo "tcp_addr=$TCP_ADDR"
    echo "tcp_port_closed=$TCP_CLOSED"
} > "$RUN_DIR/socket-check.txt"
cat "$RUN_DIR/socket-check.txt" >> "$LOG"
check "[F5] Socket Unix liberado tras el cierre (liberado: $SOCKET_GONE)" \
    "$([[ $SOCKET_GONE -eq 1 ]] && echo 0 || echo 1)"
check "[F5] El puerto TCP $TCP_PORT ya no acepta conexiones (cerrado: $TCP_CLOSED)" \
    "$([[ $TCP_CLOSED -eq 1 ]] && echo 0 || echo 1)"

# ── Registro del daemon (RF-25, RNF-29) ──────────────────────────────────────
CLEAN_LOG=$(sed 's/\x1b\[[0-9;]*m//g' "$RUN_DIR/daemon.log" 2>/dev/null)
N_LOG_QUEUE=$(grep -ciE "cola está llena \(capacidad: $QUEUE_CAP\)" <<< "$CLEAN_LOG" || true)
N_LOG_CLIENT=$(grep -iE 'Conexión rechazada' <<< "$CLEAN_LOG" | grep -ciE "límite de $MAX_CLIENTS clientes" || true)
grep -iE "cola está llena|Conexión rechazada" <<< "$CLEAN_LOG" > "$RUN_DIR/rejection-log-lines.txt"
check "[LOG] daemon.log registra los 4 rechazos por cola llena (capacidad $QUEUE_CAP) (entradas: $N_LOG_QUEUE)" \
    "$([[ "$N_LOG_QUEUE" -ge 4 ]] && echo 0 || echo 1)"
check "[LOG] daemon.log registra los 2 rechazos por límite de $MAX_CLIENTS clientes (entradas: $N_LOG_CLIENT)" \
    "$([[ "$N_LOG_CLIENT" -ge 2 ]] && echo 0 || echo 1)"

rm -rf "$PARTS" "$HOLD_DIR"

finish_run
