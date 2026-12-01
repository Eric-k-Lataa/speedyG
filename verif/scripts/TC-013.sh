#!/bin/bash
# verif/scripts/TC-013.sh
#
# TC-013 — Configuración del servicio y resumen de salud
#
# Prerrequisito: cargo build (desde la raíz del repositorio) y python3.
#
# Uso:
#   bash verif/scripts/TC-013.sh
#
# Códigos de salida: 0 = PASS, 1 = FAIL, 3 = BLOCKED.
#
# Requisitos evaluados (context/05, TC-013 → RF-16, RF-24):
#   - RF-16 : configuración de directorio de datos, límite de concurrencia,
#             interfaz y puerto; los valores inválidos se rechazan al arrancar.
#   - RF-24 : `health` informa servicio activo, trabajos en ejecución, trabajos
#             en cola y errores recientes.
#
# Formato de mensaje (ADR-06): una línea JSON delimitada por \n
#     {"version":"<major>.<minor>","command":"<comando>"}
# La versión se lee de src/protocol.rs (proto_version en lib/common.sh).
#
# Los resultados esperados se derivan de RF-16, RF-24 y de la tabla de
# configuración de docs/technical-guide/README.md §6, no del comportamiento
# observado del código.
#
# BLOCKED: si `health` no informa errores (RF-24) la comprobación H2 se registra
# como BLOCKED (funcionalidad ausente), no como FAIL del resto del caso.
#
# Resultados en:
#   verif/results/TC-013/<AAAAMMDD-HHMMSS-PID>/

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

PROBE_PY="$SCRIPT_DIR/lib/net_probe.py"

setup_run_env "TC-013"

if ! command -v python3 &>/dev/null; then
    block "python3 no disponible; no se puede elegir un puerto libre ni consultar por TCP"
    finish_run
fi

PROTO_VER="$(proto_version)" || {
    block "no se pudo leer la versión del protocolo de src/protocol.rs"
    finish_run
}

# ── Parámetros del caso ──────────────────────────────────────────────────────
MAX_CURRENT=2
QUEUE_CAP=4
GRACE_MS=3000
TCP_HOST="127.0.0.1"
TCP_PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null)"
if [[ -z "$TCP_PORT" ]]; then
    block "no se pudo obtener un puerto TCP libre"
    finish_run
fi

CARGO_VERSION="$(sed -nE 's/^version = "([^"]+)".*/\1/p' "$REPO_ROOT/Cargo.toml" | head -1)"

{
    echo "proto_version=$PROTO_VER"
    echo "tcp_addr=$TCP_HOST:$TCP_PORT"
    echo "max_current=$MAX_CURRENT"
    echo "queue_cap=$QUEUE_CAP"
    echo "grace_ms=$GRACE_MS"
    echo "cargo_version=$CARGO_VERSION"
} >> "$RUN_DIR/environment.txt"

# ── Helpers ──────────────────────────────────────────────────────────────────
# Sobre JSON del protocolo (escapa \ y ").
msg() {
    local c="${1//\\/\\\\}"
    c="${c//\"/\\\"}"
    printf '{"version":"%s","command":"%s"}' "$PROTO_VER" "$c"
}

# Valor de una línea clave=valor de la respuesta de `health`.
hv() { grep -E "^$2=" <<< "$1" | head -1 | cut -d= -f2; }

job_id() { grep -oE 'Job #[0-9]+' <<< "$1" | head -1 | grep -oE '[0-9]+'; }

# Consulta `health` por TCP con la sonda (mismo mensaje que enviaría un cliente remoto).
tcp_health() {
    printf '%s\n' "$(msg health)" > "$RUN_DIR/health.req"
    python3 "$PROBE_PY" --tcp "$TCP_HOST:$TCP_PORT" --payload-file "$RUN_DIR/health.req" \
        --eof --idle 3 2>/dev/null
}

wait_tcp() {   # wait_tcp <segundos>
    local i=0
    while [[ $i -lt $1 ]]; do
        timeout 2 bash -c "exec 3<>/dev/tcp/$TCP_HOST/$TCP_PORT" 2>/dev/null && return 0
        sleep 1; i=$((i + 1))
    done
    return 1
}

# Valor de <clave> en la línea "Configuración cargada" de un log (sin colores ANSI).
cfg_val() {   # cfg_val <archivo> <clave>
    sed 's/\x1b\[[0-9;]*m//g' "$1" 2>/dev/null | grep "Configuración cargada" | tail -1 \
        | grep -oE "${2}=[^ ]+" | head -1 | cut -d= -f2
}

# Ejecuta un daemon aparte (socket y datos propios, sin tocar el daemon principal)
# durante <segundos> como máximo. Las variables SPEEDYG_* se pasan como prefijo:
#   SPEEDYG_QUEUE_CAP=0 cfg_probe nombre 3 --tcp-enabled false
# Deja la salida (stdout+stderr, sin ANSI) en cfg-<nombre>.out y el código en CFG_RC
# (124 = seguía en ejecución al agotarse el tiempo).
cfg_probe() {
    local name="$1" secs="$2"; shift 2
    local pdir="$RUN_DIR/probe-$name" sock
    mkdir -p "$pdir/data"
    sock="$(mktemp -u "/tmp/speedyg-TC013-$name-XXXXXX.sock")"
    env SPEEDYG_DB="$pdir/data/speedyg.db" SPEEDYG_JSON="$pdir/data/scheduler.json" \
        timeout -s TERM "$secs" "$DAEMON_BIN" --socket "$sock" --data-dir "$pdir/data" "$@" \
        > "$RUN_DIR/cfg-$name.out" 2>&1
    CFG_RC=$?
    rm -f "$sock"
    sed -i 's/\x1b\[[0-9;]*m//g' "$RUN_DIR/cfg-$name.out"
    echo "$name: rc=$CFG_RC args=$*" >> "$RUN_DIR/cfg-probes.txt"
}

require_binaries
: > "$RUN_DIR/cfg-probes.txt"

# ══ A. Valores inválidos o inseguros se rechazan al arrancar (RF-16) ═════════
echo "" | tee -a "$LOG"
echo "[A] Configuración inválida" | tee -a "$LOG"

SPEEDYG_QUEUE_CAP=0 cfg_probe inv-queue-env 5 --tcp-enabled false
check "[A1] SPEEDYG_QUEUE_CAP=0: el daemon no arranca (código de salida 1, obtenido: $CFG_RC)" \
    "$([[ "$CFG_RC" -eq 1 ]] && echo 0 || echo 1)"
check "[A1] El mensaje de error nombra el parámetro 'queue_cap'" \
    "$(grep -qi 'queue_cap' "$RUN_DIR/cfg-inv-queue-env.out" && echo 0 || echo 1)"

cfg_probe inv-current 5 --max-current 0 --tcp-enabled false
check "[A2] --max-current 0: el daemon no arranca (código: $CFG_RC)" \
    "$([[ "$CFG_RC" -eq 1 ]] && echo 0 || echo 1)"
check "[A2] El mensaje de error nombra el parámetro 'max_current'" \
    "$(grep -qi 'max_current' "$RUN_DIR/cfg-inv-current.out" && echo 0 || echo 1)"

cfg_probe inv-port 5 --tcp-enabled true --tcp-port abc
check "[A3] --tcp-port no numérico: el daemon no arranca (código: $CFG_RC)" \
    "$([[ "$CFG_RC" -eq 1 ]] && echo 0 || echo 1)"
check "[A3] El mensaje de error nombra el parámetro '--tcp-port'" \
    "$(grep -qi 'tcp-port' "$RUN_DIR/cfg-inv-port.out" && echo 0 || echo 1)"

cfg_probe inv-host 5 --tcp-enabled true --tcp-host no-es-una-ip --tcp-port 7999
check "[A4] --tcp-host que no es una IP: el daemon no arranca (código: $CFG_RC)" \
    "$([[ "$CFG_RC" -eq 1 ]] && echo 0 || echo 1)"
check "[A4] El mensaje de error nombra el parámetro 'tcp_host'" \
    "$(grep -qi 'tcp_host' "$RUN_DIR/cfg-inv-host.out" && echo 0 || echo 1)"

cfg_probe inv-public 5 --tcp-enabled true --tcp-host 0.0.0.0 --tcp-port 7999
check "[A5] Interfaz no loopback (0.0.0.0) sin allow-list: el daemon no arranca (código: $CFG_RC)" \
    "$([[ "$CFG_RC" -eq 1 ]] && echo 0 || echo 1)"
check "[A5] El mensaje de error indica que falta la allow-list" \
    "$(grep -qiE 'allow-?list' "$RUN_DIR/cfg-inv-public.out" && echo 0 || echo 1)"

# ══ B. Valores por defecto y precedencia CLI > entorno > defecto (RF-16) ═════
echo "" | tee -a "$LOG"
echo "[B] Valores por defecto y precedencia" | tee -a "$LOG"

cfg_probe defaults 3 --tcp-enabled false
B_Q="$(cfg_val "$RUN_DIR/cfg-defaults.out" queue_cap)"
B_M="$(cfg_val "$RUN_DIR/cfg-defaults.out" max_current)"
B_G="$(cfg_val "$RUN_DIR/cfg-defaults.out" grace_ms)"
B_H="$(cfg_val "$RUN_DIR/cfg-defaults.out" tcp_host)"
B_P="$(cfg_val "$RUN_DIR/cfg-defaults.out" tcp_port)"
check "[B1] Valores por defecto documentados (queue_cap=3, max_current=3, grace_ms=5000, tcp_host=127.0.0.1, tcp_port=7878; obtenidos: ${B_Q:-n/a}, ${B_M:-n/a}, ${B_G:-n/a}, ${B_H:-n/a}, ${B_P:-n/a})" \
    "$([[ "$B_Q" == 3 && "$B_M" == 3 && "$B_G" == 5000 && "$B_H" == 127.0.0.1 && "$B_P" == 7878 ]] && echo 0 || echo 1)"

SPEEDYG_QUEUE_CAP=2 SPEEDYG_MAX_CURRENT=5 cfg_probe precedence 3 --queue-cap 7 --tcp-enabled false
P_Q="$(cfg_val "$RUN_DIR/cfg-precedence.out" queue_cap)"
P_M="$(cfg_val "$RUN_DIR/cfg-precedence.out" max_current)"
check "[B2] La bandera CLI prevalece sobre la variable de entorno (queue_cap: esperado 7, obtenido ${P_Q:-n/a})" \
    "$([[ "$P_Q" == 7 ]] && echo 0 || echo 1)"
check "[B3] La variable de entorno prevalece sobre el defecto (max_current: esperado 5, obtenido ${P_M:-n/a})" \
    "$([[ "$P_M" == 5 ]] && echo 0 || echo 1)"

check "[B4] Con --tcp-enabled false el log indica que el listener TCP está deshabilitado" \
    "$(grep -q 'Listener TCP deshabilitado' "$RUN_DIR/cfg-defaults.out" && echo 0 || echo 1)"

# ══ C. Configuración efectiva del daemon bajo prueba (RF-16) ═════════════════
echo "" | tee -a "$LOG"
echo "[C] Configuración efectiva" | tee -a "$LOG"

start_daemon --max-current "$MAX_CURRENT" --queue-cap "$QUEUE_CAP" --grace-ms "$GRACE_MS" \
    --tcp-enabled true --tcp-host "$TCP_HOST" --tcp-port "$TCP_PORT"

require_daemon_config "max_current=$MAX_CURRENT" "queue_cap=$QUEUE_CAP" "grace_ms=$GRACE_MS" \
    "tcp_enabled=true" "tcp_host=$TCP_HOST" "tcp_port=$TCP_PORT" \
    "data_dir=$DATA_DIR" "socket_path=$SOCKET"

wait_tcp 10 || true
DLOG="$RUN_DIR/daemon.log"
check "[C1] El log registra la escucha en el socket Unix configurado" \
    "$(sed 's/\x1b\[[0-9;]*m//g' "$DLOG" | grep -q "escuchando en $SOCKET" && echo 0 || echo 1)"
check "[C2] El log registra la escucha TCP en $TCP_HOST:$TCP_PORT" \
    "$(sed 's/\x1b\[[0-9;]*m//g' "$DLOG" | grep -q "escuchando por TCP en $TCP_HOST:$TCP_PORT" && echo 0 || echo 1)"

if command -v ss &>/dev/null; then
    ss -ltn > "$RUN_DIR/ss-listen.txt" 2>&1
    check "[C3] El puerto $TCP_PORT escucha solo en $TCP_HOST (no en 0.0.0.0, '*' ni '[::]')" \
        "$( { grep -qE "$TCP_HOST:$TCP_PORT\b" "$RUN_DIR/ss-listen.txt" \
              && ! grep -qE "(0\.0\.0\.0|\*|\[::\]):$TCP_PORT\b" "$RUN_DIR/ss-listen.txt"; } && echo 0 || echo 1)"
else
    block "[C3] 'ss' no disponible; no se pudo comprobar la interfaz de escucha"
fi

# El directorio de datos configurado es el que usa el servicio.
OUT_FIRST="$(client echo config_ok 2>&1)"
FIRST_ID="$(job_id "$OUT_FIRST")"
echo "$OUT_FIRST" > "$RUN_DIR/first-job.txt"
check "[C4] Se acepta un primer trabajo (id: ${FIRST_ID:-ninguno})" \
    "$([[ -n "$FIRST_ID" ]] && echo 0 || echo 1)"
sleep 1
{ ls -l "$DATA_DIR"; } > "$RUN_DIR/data-dir.txt" 2>&1
check "[C5] La bitácora events.jsonl se crea en el directorio de datos configurado" \
    "$([[ -s "$DATA_DIR/events.jsonl" ]] && echo 0 || echo 1)"
check "[C6] La base de datos se crea en la ruta configurada (SPEEDYG_DB)" \
    "$([[ -f "$SPEEDYG_DB" ]] && echo 0 || echo 1)"

# ══ D. Resumen de salud en reposo (RF-24) ════════════════════════════════════
echo "" | tee -a "$LOG"
echo "[D] Salud en reposo" | tee -a "$LOG"

wait_job_state "$FIRST_ID" "Succeeded" 10 || true
H0="$(client health 2>&1)"
echo "$H0" > "$RUN_DIR/health-idle.txt"
check "[D1] health informa servicio activo (status=active)" \
    "$(health_is_ok "$H0" && echo 0 || echo 1)"
check "[D2] health informa la versión del servicio (esperada $CARGO_VERSION, obtenida $(hv "$H0" service_version))" \
    "$([[ "$(hv "$H0" service_version)" == "$CARGO_VERSION" ]] && echo 0 || echo 1)"
check "[D3] health informa 0 trabajos en ejecución y 0 en cola" \
    "$([[ "$(hv "$H0" running)" == 0 && "$(hv "$H0" queued)" == 0 ]] && echo 0 || echo 1)"
check "[D4] health informa la capacidad de la cola configurada (esperada $QUEUE_CAP, obtenida $(hv "$H0" queue_capacity))" \
    "$([[ "$(hv "$H0" queue_capacity)" == "$QUEUE_CAP" ]] && echo 0 || echo 1)"

UP1="$(hv "$H0" uptime_seconds)"
sleep 2
UP2="$(hv "$(client health 2>&1)" uptime_seconds)"
check "[D5] uptime_seconds es entero y crece con el tiempo ($UP1 -> $UP2)" \
    "$([[ "$UP1" =~ ^[0-9]+$ && "$UP2" =~ ^[0-9]+$ && "$UP2" -ge $((UP1 + 1)) ]] && echo 0 || echo 1)"

# ══ E. Errores en el resumen de salud (RF-24) ════════════════════════════════
echo "" | tee -a "$LOG"
echo "[E] Errores en el resumen de salud" | tee -a "$LOG"

OUT_FAIL="$(client false 2>&1)"
FAIL_ID="$(job_id "$OUT_FAIL")"
wait_job_state "$FAIL_ID" "Failed" 10 || true
check "[E1] El trabajo 'false' termina en Failed (id: ${FAIL_ID:-ninguno})" \
    "$([[ -n "$FAIL_ID" ]] && job_state "$(client status "$FAIL_ID" 2>&1)" | grep -qx Failed && echo 0 || echo 1)"

H_ERR="$(client health 2>&1)"
echo "$H_ERR" > "$RUN_DIR/health-after-failure.txt"
ERR_LINE="$(grep -E '^(errors|errores|failed|failed_jobs)=[0-9]+$' <<< "$H_ERR" | head -1 || true)"
RECENT_LINE="$(grep -E '^recent_errors=' <<< "$H_ERR" | head -1 || true)"
if [[ -n "$ERR_LINE" ]]; then
    check "[E2] health informa al menos 1 error tras un trabajo fallido ($ERR_LINE)" \
        "$([[ "${ERR_LINE#*=}" -ge 1 ]] && echo 0 || echo 1)"
elif [[ -n "$RECENT_LINE" ]]; then
    # recent_errors es un arreglo JSON con los últimos registros WARN de la bitácora.
    check "[E2] health informa errores recientes tras un trabajo fallido (recent_errors contiene job_error del trabajo ${FAIL_ID:-?})" \
        "$([[ "${RECENT_LINE#*=}" == *'"event":"job_error"'* ]] && echo 0 || echo 1)"
else
    block "[E2] health no informa errores (RF-24 exige: activo, en ejecución, en cola y errores); campos recibidos: $(cut -d= -f1 <<< "$H_ERR" | tr '\n' ' ')"
fi

# ══ F. Salud bajo carga (RF-24) ══════════════════════════════════════════════
echo "" | tee -a "$LOG"
echo "[F] Salud bajo carga" | tee -a "$LOG"

declare -a RUN_IDS=() QUEUED_IDS=()
for d in 3201 3202; do
    id="$(job_id "$(client sleep "$d" 2>&1)")"
    RUN_IDS+=("$id")
    wait_job_state "$id" "Running" 10 || true
done
for d in 3203 3204; do
    QUEUED_IDS+=("$(job_id "$(client sleep "$d" 2>&1)")")
done
sleep 1

H_LOAD="$(client health 2>&1)"
echo "$H_LOAD" > "$RUN_DIR/health-load.txt"
check "[F1] Con $MAX_CURRENT en ejecución y 2 en cola, health informa running=$MAX_CURRENT (obtenido $(hv "$H_LOAD" running))" \
    "$([[ "$(hv "$H_LOAD" running)" == "$MAX_CURRENT" ]] && echo 0 || echo 1)"
check "[F2] health informa queued=2 (obtenido $(hv "$H_LOAD" queued))" \
    "$([[ "$(hv "$H_LOAD" queued)" == 2 ]] && echo 0 || echo 1)"
check "[F3] La capacidad de la cola no cambia con la carga (queue_capacity=$(hv "$H_LOAD" queue_capacity))" \
    "$([[ "$(hv "$H_LOAD" queue_capacity)" == "$QUEUE_CAP" ]] && echo 0 || echo 1)"

# Los valores del resumen coinciden con el estado real de los trabajos (consulta independiente).
N_RUN="$(client status running 2>&1 | grep -c '^Job #' || true)"
N_QUE="$(client status queued 2>&1 | grep -c '^Job #' || true)"
check "[F4] health coincide con 'status running' ($N_RUN) y 'status queued' ($N_QUE)" \
    "$([[ "$(hv "$H_LOAD" running)" == "$N_RUN" && "$(hv "$H_LOAD" queued)" == "$N_QUE" ]] && echo 0 || echo 1)"

# RF-16: la interfaz y el puerto configurados atienden solicitudes. La equivalencia
# completa local/remota (RF-19) se verifica en TC-010, no aquí.
H_TCP="$(tcp_health)"
echo "$H_TCP" > "$RUN_DIR/health-tcp.txt"
check "[F5] El puerto configurado ($TCP_HOST:$TCP_PORT) atiende 'health' y reporta status=active" \
    "$(health_is_ok "$H_TCP" && echo 0 || echo 1)"

# ══ G. Salud tras liberar la carga (RF-24) ═══════════════════════════════════
echo "" | tee -a "$LOG"
echo "[G] Salud tras cancelar" | tee -a "$LOG"

for id in "${QUEUED_IDS[@]}" "${RUN_IDS[@]}"; do
    client cancel "$id" >/dev/null 2>&1
done
for _ in $(seq 1 10); do
    H_END="$(client health 2>&1)"
    [[ "$(hv "$H_END" running)" == 0 && "$(hv "$H_END" queued)" == 0 ]] && break
    sleep 1
done
echo "$H_END" > "$RUN_DIR/health-end.txt"
check "[G1] Tras cancelar todo, health vuelve a running=0 y queued=0 (obtenido $(hv "$H_END" running)/$(hv "$H_END" queued))" \
    "$([[ "$(hv "$H_END" running)" == 0 && "$(hv "$H_END" queued)" == 0 ]] && echo 0 || echo 1)"
check "[G2] El servicio sigue activo al terminar" \
    "$(health_is_ok "$H_END" && echo 0 || echo 1)"

finish_run
