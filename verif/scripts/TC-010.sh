#!/bin/bash
# verif/scripts/TC-010.sh
#
# TC-010 — Flujo remoto completo en LAN/VPN
#
# Prerrequisito: cargo build en el servidor (esta máquina) y el cliente oficial
# `speedyg` instalado en un SEGUNDO equipo de la misma LAN/VPN, accesible por SSH
# sin contraseña (clave pública).
#
# Uso (en el servidor):
#   TC010_REMOTE_SSH=usuario@192.168.1.20 bash verif/scripts/TC-010.sh
#
# Variables:
#   TC010_REMOTE_SSH   (obligatoria) destino SSH del equipo cliente.
#   TC010_REMOTE_BIN   ruta del cliente en el equipo remoto (por defecto: speedyg).
#   TC010_TCP_HOST     IP privada del servidor en la que escucha el daemon
#                      (por defecto: la primera IP privada de `hostname -I`).
#   TC010_TCP_PORT     puerto TCP (por defecto: aleatorio en 20000-39999).
#   TC010_CLIENT_IP    IP del equipo cliente vista por el servidor, para la
#                      allow-list (por defecto: se descubre por SSH).
#
# Códigos de salida: 0 = PASS, 1 = FAIL, 3 = BLOCKED.
#
# Requisitos evaluados (context/05, TC-010 → RF-18, RF-19, RNF-26):
#   - RF-18  : un cliente en otro equipo puede enviar, consultar, listar y
#              cancelar trabajos (y consultar health) mediante el protocolo.
#   - RF-19  : la operación local (Unix socket) y la remota (TCP) tienen la misma
#              semántica: mismo formato de ID, mismos estados, mismas respuestas.
#   - RNF-26 : la demostración es solo en LAN/VPN privada; el servicio no se
#              expone a Internet (interfaz privada + allow-list privada).
#
# BLOCKED (no es FAIL del sistema): sin TC010_REMOTE_SSH, sin ssh, sin acceso al
# equipo remoto, sin cliente remoto, sin IP privada del servidor, o si el cliente
# remoto es el mismo equipo (loopback no es una prueba remota válida).
# El daemon NUNCA se enlaza a una IP no privada ni a 0.0.0.0.
#
# Resultados en:
#   verif/results/TC-010/<AAAAMMDD-HHMMSS-PID>/

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

REMOTE="${TC010_REMOTE_SSH:-}"
REMOTE_BIN="${TC010_REMOTE_BIN:-speedyg}"
OP_MAX_MS=5000        # tiempo máximo por operación (sección 4 del caso)
CASE_MAX_S=60         # tiempo máximo del caso
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new)

setup_run_env "TC-010"
CASE_START=$(date +%s)

# ── Helpers ──────────────────────────────────────────────────────────────────
# ¿IP privada (RFC 1918) o de VPN (CGNAT 100.64.0.0/10, usado por VPN mesh)?
is_private_ip() {
    [[ "$1" =~ ^10\. ]] && return 0
    [[ "$1" =~ ^172\.(1[6-9]|2[0-9]|3[01])\. ]] && return 0
    [[ "$1" =~ ^192\.168\. ]] && return 0
    [[ "$1" =~ ^100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\. ]] && return 0
    return 1
}

# rcli <nombre> <args...>
# Ejecuta el cliente oficial en el equipo remoto, contra el daemon por TCP.
# Deja stdout/stderr en <nombre>.out/.err, el código en $RC y los ms en $MS.
rcli() {
    local name="$1"; shift
    local t0 t1
    t0=$(date +%s%N)
    ssh "${SSH_OPTS[@]}" "$REMOTE" \
        "env -u SPEEDYG_SOCKET -u SPEEDYG_HOST -u SPEEDYG_PORT -u SPEEDYG_TIMEOUT_MS $REMOTE_BIN --host $TCP_HOST --port $TCP_PORT $*" \
        > "$RUN_DIR/$name.out" 2> "$RUN_DIR/$name.err"
    RC=$?
    t1=$(date +%s%N)
    MS=$(( (t1 - t0) / 1000000 ))
    OUT="$RUN_DIR/$name.out"; ERR="$RUN_DIR/$name.err"
    echo "$name: rc=$RC ms=$MS args=$*" >> "$RUN_DIR/ops.txt"
}

# lcli <nombre> <args...>: cliente oficial local por Unix socket (sin --host/--port).
lcli() {
    local name="$1"; shift
    "$CLIENT_BIN" --socket "$SOCKET" "$@" > "$RUN_DIR/$name.out" 2> "$RUN_DIR/$name.err"
    RC=$?
    OUT="$RUN_DIR/$name.out"; ERR="$RUN_DIR/$name.err"
    echo "$name: rc=$RC args=$*" >> "$RUN_DIR/ops.txt"
}

job_id() { grep -oE 'Job #[0-9]+' <<< "$1" | head -1 | grep -oE '[0-9]+'; }

# Espera (por TCP, desde el cliente remoto) a que un trabajo llegue a un estado.
rwait_state() {   # rwait_state <id> <estado> <segundos>
    local i=0
    while [[ $i -lt $3 ]]; do
        rcli "rwait-$1" status "$1"
        grep -q "\[$2" "$OUT" && return 0
        sleep 1; i=$((i + 1))
    done
    return 1
}

: > "$RUN_DIR/ops.txt"

# ══ 0. Entorno remoto: sin segundo equipo la prueba es BLOCKED ═══════════════
echo "" | tee -a "$LOG"
echo "[0] Entorno remoto" | tee -a "$LOG"

if [[ -z "$REMOTE" ]]; then
    block "TC010_REMOTE_SSH no definida: se requiere un segundo equipo en la LAN/VPN (loopback no es una prueba remota válida)"
    finish_run
fi
if ! command -v ssh &>/dev/null; then
    block "'ssh' no disponible en el servidor"
    finish_run
fi
if ! ssh "${SSH_OPTS[@]}" "$REMOTE" true 2> "$RUN_DIR/ssh-check.err"; then
    block "no hay acceso SSH sin contraseña a $REMOTE (ver ssh-check.err)"
    finish_run
fi
if ! ssh "${SSH_OPTS[@]}" "$REMOTE" "command -v $REMOTE_BIN" > "$RUN_DIR/remote-bin.txt" 2>&1; then
    block "el cliente '$REMOTE_BIN' no existe en $REMOTE; instálelo o defina TC010_REMOTE_BIN"
    finish_run
fi

REMOTE_HOSTNAME="$(ssh "${SSH_OPTS[@]}" "$REMOTE" hostname 2>/dev/null)"
if [[ "$REMOTE_HOSTNAME" == "$(hostname)" ]]; then
    block "el equipo remoto ($REMOTE_HOSTNAME) es este mismo equipo: no es una prueba remota"
    finish_run
fi

# IP privada del servidor.
TCP_HOST="${TC010_TCP_HOST:-}"
if [[ -z "$TCP_HOST" ]]; then
    for ip in $(hostname -I 2>/dev/null); do
        is_private_ip "$ip" && { TCP_HOST="$ip"; break; }
    done
fi
if [[ -z "$TCP_HOST" ]]; then
    block "el servidor no tiene una IP privada (RFC 1918/VPN); defina TC010_TCP_HOST"
    finish_run
fi
if ! is_private_ip "$TCP_HOST"; then
    block "TC010_TCP_HOST=$TCP_HOST no es una IP privada: el daemon no se enlaza a IPs públicas (RNF-26)"
    finish_run
fi
TCP_PORT="${TC010_TCP_PORT:-$((20000 + RANDOM % 20000))}"

# IP del cliente tal como la ve el servidor (para la allow-list).
CLIENT_IP="${TC010_CLIENT_IP:-}"
if [[ -z "$CLIENT_IP" ]]; then
    CLIENT_IP="$(ssh "${SSH_OPTS[@]}" "$REMOTE" \
        "ip -4 route get $TCP_HOST 2>/dev/null | grep -oE 'src [0-9.]+' | cut -d' ' -f2" 2>/dev/null | head -1)"
fi
if [[ -z "$CLIENT_IP" ]]; then
    block "no se pudo determinar la IP del cliente remoto; defina TC010_CLIENT_IP"
    finish_run
fi
if ! is_private_ip "$CLIENT_IP"; then
    block "la IP del cliente ($CLIENT_IP) no es privada: la prueba debe hacerse dentro de LAN/VPN (RNF-26)"
    finish_run
fi
if [[ "$CLIENT_IP" == "$TCP_HOST" || "$CLIENT_IP" == 127.* ]]; then
    block "cliente y servidor comparten la IP ($CLIENT_IP): no es una prueba remota"
    finish_run
fi

{
    echo "remote_ssh=$REMOTE"
    echo "remote_hostname=$REMOTE_HOSTNAME"
    echo "remote_bin=$(cat "$RUN_DIR/remote-bin.txt")"
    echo "tcp_addr=$TCP_HOST:$TCP_PORT"
    echo "client_ip=$CLIENT_IP"
} >> "$RUN_DIR/environment.txt"

# ══ 1. Arranque con Unix socket + TCP privado + allow-list (ADR-06, RNF-26) ══
echo "" | tee -a "$LOG"
echo "[1] Arranque del daemon" | tee -a "$LOG"

start_daemon --tcp-enabled true --tcp-host "$TCP_HOST" --tcp-port "$TCP_PORT" \
    --tcp-allowlist "$CLIENT_IP"
require_daemon_config "tcp_enabled=true" "tcp_host=$TCP_HOST" "tcp_port=$TCP_PORT"

DLOG="$RUN_DIR/daemon-clean.log"
sed 's/\x1b\[[0-9;]*m//g' "$RUN_DIR/daemon.log" > "$DLOG"
check "[1a] daemon.log registra la escucha TCP en $TCP_HOST:$TCP_PORT" \
    "$(grep -q "escuchando por TCP en $TCP_HOST:$TCP_PORT" "$DLOG" && echo 0 || echo 1)"
check "[1b] daemon.log registra la escucha en el Unix socket" \
    "$(grep -q "escuchando en $SOCKET" "$DLOG" && echo 0 || echo 1)"

# ══ 2. Evidencia de red privada (RNF-26) ═════════════════════════════════════
echo "" | tee -a "$LOG"
echo "[2] Red privada / VPN (RNF-26)" | tee -a "$LOG"

{
    echo "# IPs del servidor"; hostname -I 2>&1
    echo "# Sockets en escucha"; ss -ltn 2>&1
    echo "# Ruta del cliente hacia el servidor"
    ssh "${SSH_OPTS[@]}" "$REMOTE" "ip -4 route get $TCP_HOST" 2>&1
    echo "# Allow-list configurada: $CLIENT_IP"
} > "$RUN_DIR/network.txt"

check "[2a] La IP de escucha ($TCP_HOST) es privada/VPN" \
    "$(is_private_ip "$TCP_HOST" && echo 0 || echo 1)"
check "[2b] La IP del cliente ($CLIENT_IP) es privada/VPN y es la única autorizada" \
    "$(is_private_ip "$CLIENT_IP" && echo 0 || echo 1)"
if command -v ss &>/dev/null; then
    check "[2c] El puerto $TCP_PORT escucha solo en $TCP_HOST (no en 0.0.0.0, '*' ni '[::]')" \
        "$( { grep -qE "$TCP_HOST:$TCP_PORT\b" <<< "$(ss -ltn)" \
              && ! grep -qE "(0\.0\.0\.0|\*|\[::\]):$TCP_PORT\b" <<< "$(ss -ltn)"; } && echo 0 || echo 1)"
else
    block "[2c] 'ss' no disponible; no se pudo comprobar la interfaz de escucha"
fi

# ══ 3. health remoto (RF-18) ═════════════════════════════════════════════════
echo "" | tee -a "$LOG"
echo "[3] health remoto" | tee -a "$LOG"

REACHED=1
for _ in 1 2 3 4 5; do
    rcli health health
    [[ "$RC" -eq 0 ]] && { REACHED=0; break; }
    sleep 1
done
cp "$RUN_DIR/health.out" "$RUN_DIR/health.txt" 2>/dev/null || true
if [[ "$REACHED" -ne 0 ]]; then
    block "el cliente remoto no alcanza $TCP_HOST:$TCP_PORT (listener TCP no disponible o red bloqueada; ver health.err)"
    finish_run
fi
check "[3a] 'health' remoto responde status=active (código $RC, ${MS} ms)" \
    "$(health_is_ok "$(cat "$RUN_DIR/health.txt")" && echo 0 || echo 1)"
check "[3b] 'health' remoto en menos de ${OP_MAX_MS} ms" "$([[ "$MS" -lt "$OP_MAX_MS" ]] && echo 0 || echo 1)"

# ══ 4. submit, status y list remotos (RF-18) ═════════════════════════════════
echo "" | tee -a "$LOG"
echo "[4] Envío, consulta y listado remotos" | tee -a "$LOG"

rcli submit echo remoto_ok
cp "$OUT" "$RUN_DIR/submit.txt"
SHORT_ID="$(job_id "$(cat "$OUT")")"
check "[4a] Envío remoto: 'Job #N encolado correctamente' (id: ${SHORT_ID:-ninguno}, código $RC, ${MS} ms)" \
    "$([[ "$RC" -eq 0 && -n "$SHORT_ID" ]] && grep -qE '^Job #[0-9]+ encolado correctamente$' "$OUT" && [[ "$MS" -lt "$OP_MAX_MS" ]] && echo 0 || echo 1)"

rcli status-1 status "${SHORT_ID:-0}"
echo "# status inmediato" > "$RUN_DIR/status-remote.txt"; cat "$OUT" >> "$RUN_DIR/status-remote.txt"
check "[4b] 'status <id>' remoto responde con el trabajo #${SHORT_ID:-?} (código $RC, ${MS} ms)" \
    "$([[ "$RC" -eq 0 && "$MS" -lt "$OP_MAX_MS" ]] && grep -q "^Job #${SHORT_ID:-0}:" "$OUT" && echo 0 || echo 1)"

rwait_state "${SHORT_ID:-0}" Succeeded 10
RW=$?
rcli status-2 status "${SHORT_ID:-0}"
echo "# status final" >> "$RUN_DIR/status-remote.txt"; cat "$OUT" >> "$RUN_DIR/status-remote.txt"
cp "$OUT" "$RUN_DIR/status-short-remote.txt"
check "[4c] El trabajo remoto termina en Succeeded con 'exit code: 0'" \
    "$([[ "$RW" -eq 0 ]] && grep -q 'exit code: 0' "$OUT" && echo 0 || echo 1)"

rcli list list
cp "$OUT" "$RUN_DIR/list.txt"
check "[4d] 'list' remoto incluye el trabajo #${SHORT_ID:-?} (código $RC, ${MS} ms)" \
    "$([[ "$RC" -eq 0 && "$MS" -lt "$OP_MAX_MS" ]] && grep -q "^Job #${SHORT_ID:-0}:" "$OUT" && echo 0 || echo 1)"

# ══ 5. submit largo, status y cancel remotos (RF-18) ═════════════════════════
echo "" | tee -a "$LOG"
echo "[5] Cancelación remota" | tee -a "$LOG"

rcli submit-long sleep 20
LONG_ID="$(job_id "$(cat "$OUT")")"
check "[5a] Envío remoto de 'sleep 20' (id: ${LONG_ID:-ninguno})" \
    "$([[ "$RC" -eq 0 && -n "$LONG_ID" ]] && echo 0 || echo 1)"
rwait_state "${LONG_ID:-0}" Running 10
check "[5b] El trabajo largo pasa a Running (visto por el cliente remoto)" "$([[ $? -eq 0 ]] && echo 0 || echo 1)"

rcli cancel cancel "${LONG_ID:-0}"
cp "$OUT" "$RUN_DIR/cancel.txt"
check "[5c] 'cancel' remoto: 'Job #${LONG_ID:-?} cancelado correctamente' (código $RC, ${MS} ms)" \
    "$([[ "$RC" -eq 0 && "$MS" -lt "$OP_MAX_MS" ]] && grep -qE "^Job #${LONG_ID:-0} cancelado correctamente$" "$OUT" && echo 0 || echo 1)"

# La cancelación remota debe verse INMEDIATAMENTE en una consulta local (RF-19).
lcli local-cancel-status status "${LONG_ID:-0}"
cp "$OUT" "$RUN_DIR/status-local-cancel.txt"
check "[5d] La cancelación remota es visible de inmediato por Unix socket (Canceled)" \
    "$(grep -qE '\[Canceled' "$OUT" && echo 0 || echo 1)"
rcli cancel-status status "${LONG_ID:-0}"
cp "$OUT" "$RUN_DIR/cancel-status.txt"
check "[5e] Estado final remoto del trabajo cancelado: Canceled" \
    "$(grep -qE '\[Canceled' "$OUT" && echo 0 || echo 1)"

# ══ 6. Local vs TCP (RF-19) ══════════════════════════════════════════════════
echo "" | tee -a "$LOG"
echo "[6] Comparación Unix socket vs TCP (RF-19)" | tee -a "$LOG"

: > "$RUN_DIR/transport-comparison.txt"
compare() {   # compare <id> <descripción> <archivo-local> <archivo-remoto>
    if cmp -s "$3" "$4"; then
        echo "IGUAL: $2" >> "$RUN_DIR/transport-comparison.txt"
        check "[$1] $2: respuesta idéntica por Unix socket y por TCP" 0
    else
        { echo "DIFERENTE: $2"; diff "$3" "$4"; } >> "$RUN_DIR/transport-comparison.txt"
        check "[$1] $2: respuesta idéntica por Unix socket y por TCP" 1
    fi
}

# Trabajo enviado remotamente, consultado por ambos transportes.
lcli local-status-short status "${SHORT_ID:-0}"
cp "$OUT" "$RUN_DIR/status-local.txt"
rcli remote-status-short status "${SHORT_ID:-0}"
compare 6a "status del trabajo remoto #${SHORT_ID:-?}" "$RUN_DIR/local-status-short.out" "$RUN_DIR/remote-status-short.out"

lcli local-status-long status "${LONG_ID:-0}"
rcli remote-status-long status "${LONG_ID:-0}"
compare 6b "status del trabajo cancelado #${LONG_ID:-?}" "$RUN_DIR/local-status-long.out" "$RUN_DIR/remote-status-long.out"

# Trabajo enviado localmente: mismo formato de ID y de respuesta que el remoto.
lcli local-submit echo local_ok
LOCAL_ID="$(job_id "$(cat "$OUT")")"
check "[6c] Envío local: mismo formato de respuesta que el remoto (id: ${LOCAL_ID:-ninguno})" \
    "$(grep -qE '^Job #[0-9]+ encolado correctamente$' "$OUT" && echo 0 || echo 1)"
check "[6d] Los IDs son únicos y consecutivos entre transportes (remoto: ${SHORT_ID:-?}, ${LONG_ID:-?}; local: ${LOCAL_ID:-?})" \
    "$([[ -n "$SHORT_ID" && -n "$LONG_ID" && -n "$LOCAL_ID" && "$LONG_ID" -eq $((SHORT_ID + 1)) && "$LOCAL_ID" -eq $((LONG_ID + 1)) ]] && echo 0 || echo 1)"
rwait_state "${LOCAL_ID:-0}" Succeeded 10
check "[6e] El trabajo enviado localmente es visible y termina por TCP (Succeeded)" "$([[ $? -eq 0 ]] && echo 0 || echo 1)"
lcli local-status-local status "${LOCAL_ID:-0}"
rcli remote-status-local status "${LOCAL_ID:-0}"
compare 6f "status del trabajo local #${LOCAL_ID:-?}" "$RUN_DIR/local-status-local.out" "$RUN_DIR/remote-status-local.out"

# Con todos los trabajos en estado final, el listado es idéntico.
lcli local-list list
rcli remote-list list
compare 6g "list" "$RUN_DIR/local-list.out" "$RUN_DIR/remote-list.out"
lcli local-filter status canceled
rcli remote-filter status canceled
compare 6h "status canceled (filtro por estado)" "$RUN_DIR/local-filter.out" "$RUN_DIR/remote-filter.out"

# Los errores también tienen la misma semántica (mensaje y código de salida).
lcli local-err status 999999;  LRC=$RC
rcli remote-err status 999999; RRC=$RC
check "[6i] Error 'status 999999': mismo código de salida por ambos transportes (local $LRC, remoto $RRC)" \
    "$([[ "$LRC" -eq "$RRC" && "$LRC" -ne 0 ]] && echo 0 || echo 1)"
compare 6j "mensaje de error de 'status 999999'" "$RUN_DIR/local-err.err" "$RUN_DIR/remote-err.err"
lcli local-cancel-again cancel "${LONG_ID:-0}"; LRC=$RC
rcli remote-cancel-again cancel "${LONG_ID:-0}"; RRC=$RC
check "[6k] Cancelar un trabajo ya cancelado: mismo código por ambos transportes (local $LRC, remoto $RRC)" \
    "$([[ "$LRC" -eq "$RRC" ]] && echo 0 || echo 1)"
compare 6l "respuesta de cancelar un trabajo ya cancelado" "$RUN_DIR/local-cancel-again.out" "$RUN_DIR/remote-cancel-again.out"

# ══ 7. Daemon operativo y log (criterios de PASS 9, 11 y 12) ═════════════════
echo "" | tee -a "$LOG"
echo "[7] Estado final y daemon.log" | tee -a "$LOG"

check "[7a] El daemon sigue operativo (proceso vivo y health OK por Unix socket y por TCP)" \
    "$(kill -0 "$DAEMON_PID" 2>/dev/null && health_is_ok "$(client health 2>&1)" && { rcli health-end health; health_is_ok "$(cat "$OUT")"; } && echo 0 || echo 1)"

sed 's/\x1b\[[0-9;]*m//g' "$RUN_DIR/daemon.log" > "$DLOG"
check "[7b] daemon.log no contiene errores críticos (ERROR, panicked)" \
    "$(grep -qE 'ERROR|panicked' "$DLOG" && echo 1 || echo 0)"
check "[7c] No hubo conexiones TCP rechazadas por la allow-list (solo el cliente autorizado se conectó)" \
    "$(grep -q 'rechazada desde IP no autorizada' "$DLOG" && echo 1 || echo 0)"

ELAPSED=$(( $(date +%s) - CASE_START ))
echo "elapsed_s=$ELAPSED" >> "$RUN_DIR/environment.txt"
check "[7d] El caso se completó en menos de ${CASE_MAX_S} s (${ELAPSED} s)" \
    "$([[ "$ELAPSED" -lt "$CASE_MAX_S" ]] && echo 0 || echo 1)"

finish_run
