#!/bin/bash
# verif/scripts/TC-011.sh
#
# TC-011 — Restricción de red
#
# Prerrequisito: cargo build en el servidor (esta máquina).
# La fase remota (sección 5 del caso) es OPCIONAL: requiere el cliente oficial
# `speedyg` en un SEGUNDO equipo de la misma LAN/VPN, accesible por SSH sin
# contraseña (clave pública). Sin ella, el rechazo de una IP no autorizada se
# comprueba desde el propio servidor con una allow-list que no contiene su IP.
#
# Uso (en el servidor):
#   bash verif/scripts/TC-011.sh
#   TC011_REMOTE_SSH=usuario@192.168.1.20 bash verif/scripts/TC-011.sh
#
# Variables:
#   TC011_TCP_HOST     IP privada del servidor en la que escucha el daemon
#                      (por defecto: la primera IP privada de `hostname -I`).
#   TC011_REMOTE_SSH   (opcional) destino SSH del equipo cliente remoto.
#   TC011_REMOTE_BIN   ruta del cliente en el equipo remoto (por defecto: speedyg).
#   TC011_CLIENT_IP    IP del equipo cliente vista por el servidor
#                      (por defecto: se descubre por SSH).
#
# Códigos de salida: 0 = PASS, 1 = FAIL, 3 = BLOCKED.
#
# Requisitos evaluados (TC-011 → RF-20, RNF-12, RNF-13):
#   - RNF-12 : por defecto el daemon no escucha en interfaces públicas
#              (solo 127.0.0.1) y rechaza escuchar fuera de loopback sin allow-list.
#   - RF-20  : solo accede la LAN/VPN autorizada; una IP que no está en la
#              allow-list es rechazada y no puede enviar ni ejecutar trabajos.
#   - RNF-13 : el acceso remoto queda limitado a localhost, subred privada o VPN;
#              el daemon escucha solo en la IP privada elegida.
#
# BLOCKED (no es FAIL del sistema): sin `ss` o `timeout`, o sin una IP privada
# en el servidor (defina TC011_TCP_HOST). Si se define TC011_REMOTE_SSH y el
# equipo remoto no es utilizable, solo la fase remota queda BLOCKED.
# El daemon NUNCA se enlaza a 0.0.0.0 ni a una IP pública en esta prueba: las
# configuraciones inseguras se prueban solo hasta su rechazo en el arranque.
#
# Resultados en:
#   verif/results/TC-011/<AAAAMMDD-HHMMSS-PID>/

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

REMOTE="${TC011_REMOTE_SSH:-}"
REMOTE_BIN="${TC011_REMOTE_BIN:-speedyg}"
CASE_MAX_S=90         # tiempo máximo del caso
CONFIG_WAIT_S=3       # espera máxima a que el daemon rechace una configuración
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new)

setup_run_env "TC-011"
CASE_START=$(date +%s)

# Variables heredadas alterarían la configuración por defecto que se evalúa.
unset SPEEDYG_TCP_ENABLED SPEEDYG_TCP_HOST SPEEDYG_TCP_PORT SPEEDYG_TCP_ALLOWLIST \
      SPEEDYG_HOST SPEEDYG_PORT SPEEDYG_TIMEOUT_MS

LOG_MARK=0
CLIENT_IP=""

# ── Helpers ──────────────────────────────────────────────────────────────────
# ¿IP privada (RFC 1918) o de VPN (CGNAT 100.64.0.0/10, usado por VPN mesh)?
is_private_ip() {
    [[ "$1" =~ ^10\. ]] && return 0
    [[ "$1" =~ ^172\.(1[6-9]|2[0-9]|3[01])\. ]] && return 0
    [[ "$1" =~ ^192\.168\. ]] && return 0
    [[ "$1" =~ ^100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\. ]] && return 0
    return 1
}

# Direcciones locales (una por línea) en las que hay un listener TCP en el puerto.
listen_addrs() {
    ss -ltn 2>/dev/null | awk -v p="$1" 'NR>1 { n = split($4, a, ":"); if (a[n] == p) print $4 }'
}

# Puerto TCP libre elegido al azar.
pick_port() {
    local p
    while :; do
        p=$((20000 + RANDOM % 20000))
        [[ -z "$(listen_addrs "$p")" ]] && { echo "$p"; return; }
    done
}

# IP privada que NO pertenece a este equipo ni al cliente remoto: sirve de
# allow-list que excluye al cliente que se prueba.
pick_deny_ip() {
    local c mine
    mine=" $(hostname -I 2>/dev/null) "
    for c in 10.254.254.253 172.31.254.253 192.168.254.253; do
        if [[ "$mine" != *" $c "* && "$c" != "$CLIENT_IP" ]]; then
            echo "$c"
            return
        fi
    done
}

# Detiene el daemon, libera el socket y lo arranca de nuevo con otros flags.
restart_daemon() {
    stop_daemon
    rm -f "$SOCKET"
    LOG_MARK=$(wc -l < "$RUN_DIR/daemon.log" 2>/dev/null || echo 0)
    start_daemon "$@"
}

# daemon.log (sin colores) desde el último arranque.
seg_log() {
    tail -n +"$((LOG_MARK + 1))" "$RUN_DIR/daemon.log" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g'
}

# tcli <nombre> <host> <puerto> <args...>
# Cliente oficial local por TCP. Deja stdout/stderr en <nombre>.out/.err y el
# código de salida en $RC.
tcli() {
    local name="$1" host="$2" port="$3"; shift 3
    "$CLIENT_BIN" --host "$host" --port "$port" --timeout-ms 3000 "$@" \
        > "$RUN_DIR/$name.out" 2> "$RUN_DIR/$name.err"
    RC=$?
    OUT="$RUN_DIR/$name.out"; ERR="$RUN_DIR/$name.err"
    echo "$name: rc=$RC args=$host:$port $*" >> "$RUN_DIR/ops.txt"
}

# rcli <nombre> <args...>: cliente oficial en el equipo remoto, por TCP.
rcli() {
    local name="$1"; shift
    ssh "${SSH_OPTS[@]}" "$REMOTE" \
        "env -u SPEEDYG_SOCKET -u SPEEDYG_HOST -u SPEEDYG_PORT -u SPEEDYG_TIMEOUT_MS $REMOTE_BIN --host $TCP_HOST --port $TCP_PORT --timeout-ms 3000 $*" \
        > "$RUN_DIR/$name.out" 2> "$RUN_DIR/$name.err"
    RC=$?
    OUT="$RUN_DIR/$name.out"; ERR="$RUN_DIR/$name.err"
    echo "$name: rc=$RC args=$*" >> "$RUN_DIR/ops.txt"
}

job_id() { grep -oE 'Job #[0-9]+' <<< "$1" | head -1 | grep -oE '[0-9]+'; }

# Intenta arrancar el daemon con una configuración insegura (sin allow-list).
# Debe rechazarla al cargar la configuración: código 1, mensaje que menciona la
# allow-list, sin listener TCP y sin crear el socket Unix.
# try_bad_config <id> <descripción> <host> [env]   (env: "1" = por variable de entorno)
try_bad_config() {
    local id="$1" desc="$2" host="$3" viaenv="${4:-}"
    local port sock rc listen created
    port="$(pick_port)"
    sock="${SOCKET%.sock}-rej-$id.sock"

    if [[ "$viaenv" == "1" ]]; then
        SPEEDYG_TCP_ENABLED=true SPEEDYG_TCP_HOST="$host" SPEEDYG_TCP_PORT="$port" \
            timeout "$CONFIG_WAIT_S" "$DAEMON_BIN" --socket "$sock" --data-dir "$DATA_DIR/rej-$id" \
            > "$RUN_DIR/rej-$id.out" 2> "$RUN_DIR/rej-$id.err"
    else
        timeout "$CONFIG_WAIT_S" "$DAEMON_BIN" --socket "$sock" --data-dir "$DATA_DIR/rej-$id" \
            --tcp-enabled true --tcp-host "$host" --tcp-port "$port" \
            > "$RUN_DIR/rej-$id.out" 2> "$RUN_DIR/rej-$id.err"
    fi
    rc=$?
    listen="$(listen_addrs "$port")"
    created=0; [[ -e "$sock" ]] && created=1
    rm -f "$sock"

    {
        echo "# $id: $desc"
        echo "tcp_host=$host via=$([[ "$viaenv" == "1" ]] && echo env || echo flag) tcp_port=$port"
        echo "rc=$rc (1 = configuración rechazada; 124 = el daemon arrancó)"
        echo "listener_en_puerto=${listen:-ninguno}"
        echo "socket_unix_creado=$created"
        echo "stderr: $(tr '\n' ' ' < "$RUN_DIR/rej-$id.err")"
        echo
    } >> "$RUN_DIR/config-rechazada.txt"

    check "[$id] $desc: el daemon rechaza la configuración sin allow-list (código $rc)" \
        "$([[ "$rc" -eq 1 ]] && grep -q 'allow-list' "$RUN_DIR/rej-$id.err" && echo 0 || echo 1)"
    check "[$id] $desc: sin listener TCP ni socket Unix tras el rechazo" \
        "$([[ -z "$listen" && "$created" -eq 0 ]] && echo 0 || echo 1)"
}

: > "$RUN_DIR/ops.txt"
: > "$RUN_DIR/config-rechazada.txt"

# ══ 0. Herramientas y topología ══════════════════════════════════════════════
echo "" | tee -a "$LOG"
echo "[0] Herramientas y topología" | tee -a "$LOG"

if ! command -v ss &>/dev/null; then
    block "'ss' no disponible: no se puede comprobar la interfaz de escucha (RNF-12)"
    finish_run
fi
if ! command -v timeout &>/dev/null; then
    block "'timeout' no disponible: no se puede acotar el arranque con configuración insegura"
    finish_run
fi

TCP_HOST="${TC011_TCP_HOST:-}"
if [[ -z "$TCP_HOST" ]]; then
    for ip in $(hostname -I 2>/dev/null); do
        is_private_ip "$ip" && { TCP_HOST="$ip"; break; }
    done
fi
DENY_IP="$(pick_deny_ip)"
{
    echo "tcp_host_privado=${TCP_HOST:-ninguno}"
    echo "allowlist_excluyente=${DENY_IP:-ninguna}"
    echo "remote_mode=$([[ -n "$REMOTE" ]] && echo lan || echo local)"
} >> "$RUN_DIR/environment.txt"
echo "[INFO] IP privada del servidor: ${TCP_HOST:-ninguna}; allow-list excluyente: ${DENY_IP:-ninguna}" | tee -a "$LOG"

# ══ 1. Valores por defecto (RNF-12) ══════════════════════════════════════════
echo "" | tee -a "$LOG"
echo "[1] Configuración por defecto (RNF-12)" | tee -a "$LOG"

P1="$(pick_port)"
start_daemon --tcp-enabled true --tcp-port "$P1"
require_daemon_config "tcp_enabled=true" "tcp_port=$P1"

HOST_DEF="$(daemon_config_value tcp_host)"
BIND_DEF="$(listen_addrs "$P1")"
{
    echo "tcp_host_por_defecto=${HOST_DEF:-n/a}"
    echo "tcp_port=$P1"
    echo "# ss -ltn (filas del puerto $P1)"
    ss -ltn 2>&1 | awk -v p="$P1" 'NR==1 { print; next } { n = split($4, a, ":"); if (a[n] == p) print }'
} > "$RUN_DIR/bind-defecto.txt"

check "[1a] Sin --tcp-host, el host por defecto es loopback (${HOST_DEF:-n/a})" \
    "$([[ "$HOST_DEF" == "127.0.0.1" ]] && echo 0 || echo 1)"
check "[1b] El puerto $P1 escucha solo en 127.0.0.1 (escucha en: ${BIND_DEF:-ninguna})" \
    "$([[ "$BIND_DEF" == "127.0.0.1:$P1" ]] && echo 0 || echo 1)"
check "[1c] No hay listener en 0.0.0.0, '*' ni '[::]' para el puerto $P1" \
    "$(grep -qE "(^|[^0-9.])(0\.0\.0\.0|\*|\[::\]):$P1\$" <<< "$BIND_DEF" && echo 1 || echo 0)"
tcli default-health 127.0.0.1 "$P1" health
check "[1d] Loopback sin allow-list puede usar el servicio por TCP (código $RC)" \
    "$([[ "$RC" -eq 0 ]] && health_is_ok "$(cat "$OUT")" && echo 0 || echo 1)"

# ══ 2. Configuraciones inseguras se rechazan al arrancar (RNF-12, RNF-13) ════
echo "" | tee -a "$LOG"
echo "[2] Configuraciones sin allow-list fuera de loopback" | tee -a "$LOG"

try_bad_config 2a "tcp_host=0.0.0.0 (todas las interfaces)" "0.0.0.0"
try_bad_config 2b "tcp_host=:: (todas las interfaces IPv6)" "::"
try_bad_config 2c "tcp_host=8.8.8.8 (IP pública)" "8.8.8.8"
try_bad_config 2d "tcp_host=0.0.0.0 por SPEEDYG_TCP_HOST" "0.0.0.0" 1
if [[ -n "$TCP_HOST" ]]; then
    try_bad_config 2e "tcp_host=$TCP_HOST (IP privada, sin allow-list)" "$TCP_HOST"
else
    block "[2e] el servidor no tiene una IP privada (RFC 1918/VPN); defina TC011_TCP_HOST"
fi

# Observación (no cuenta como PASS/FAIL): el daemon no valida qué IPs entran en
# la allow-list; una IP pública en ella sería aceptada.
OBS_PORT="$(pick_port)"
env SPEEDYG_DB="$DATA_DIR/obs.db" SPEEDYG_JSON="$DATA_DIR/obs.json" \
    timeout "$CONFIG_WAIT_S" "$DAEMON_BIN" --socket "${SOCKET%.sock}-obs.sock" --data-dir "$DATA_DIR/obs" \
    --tcp-enabled true --tcp-host 127.0.0.1 --tcp-port "$OBS_PORT" --tcp-allowlist 8.8.8.8 \
    > /dev/null 2>&1
OBS_RC=$?
rm -f "${SOCKET%.sock}-obs.sock"
{
    echo "allow-list con IP pública (8.8.8.8), tcp_host=127.0.0.1: rc=$OBS_RC"
    if [[ "$OBS_RC" -eq 124 ]]; then
        echo "El daemon acepta una IP pública en la allow-list: no valida el rango de las IPs autorizadas."
    else
        echo "El daemon rechaza una IP pública en la allow-list."
    fi
} > "$RUN_DIR/observaciones.txt"
echo "[INFO] $(tail -1 "$RUN_DIR/observaciones.txt") (ver observaciones.txt)" | tee -a "$LOG"

# ══ 3. IP privada + allow-list que NO incluye al cliente (RF-20, RNF-13) ═════
echo "" | tee -a "$LOG"
echo "[3] Cliente fuera de la allow-list" | tee -a "$LOG"

if [[ -z "$TCP_HOST" || -z "$DENY_IP" ]]; then
    block "[3] falta una IP privada del servidor o una IP para la allow-list excluyente"
else
    P3="$(pick_port)"
    restart_daemon --tcp-enabled true --tcp-host "$TCP_HOST" --tcp-port "$P3" --tcp-allowlist "$DENY_IP"
    require_daemon_config "tcp_enabled=true" "tcp_host=$TCP_HOST" "tcp_port=$P3"

    BIND_PRIV="$(listen_addrs "$P3")"
    {
        echo "# IPs del servidor"; hostname -I 2>&1
        echo "# ss -ltn completo"; ss -ltn 2>&1
        echo "# Configuración: tcp_host=$TCP_HOST tcp_port=$P3 allow-list=$DENY_IP"
    } > "$RUN_DIR/network.txt"
    {
        echo "tcp_host=$TCP_HOST tcp_port=$P3 allowlist=$DENY_IP"
        echo "listener_en_puerto=${BIND_PRIV:-ninguno}"
    } > "$RUN_DIR/bind-privado.txt"

    check "[3a] El puerto $P3 escucha solo en $TCP_HOST (escucha en: ${BIND_PRIV:-ninguna})" \
        "$([[ "$BIND_PRIV" == "$TCP_HOST:$P3" ]] && echo 0 || echo 1)"
    check "[3b] La IP de escucha ($TCP_HOST) y la allow-list ($DENY_IP) son privadas/VPN" \
        "$(is_private_ip "$TCP_HOST" && is_private_ip "$DENY_IP" && echo 0 || echo 1)"

    tcli denied-loopback 127.0.0.1 "$P3" health
    check "[3c] El puerto no responde en loopback: solo escucha en la IP privada (código $RC)" \
        "$([[ "$RC" -eq 3 ]] && ! health_is_ok "$(cat "$OUT")" && echo 0 || echo 1)"

    : > "$RUN_DIR/acceso-denegado.txt"
    for n in 1 2 3; do
        tcli denied-health "$TCP_HOST" "$P3" health
        {
            echo "# intento $n: health desde $TCP_HOST (no está en la allow-list)"
            echo "rc=$RC"; echo "stdout: $(cat "$OUT")"; echo "stderr: $(cat "$ERR")"
        } >> "$RUN_DIR/acceso-denegado.txt"
        [[ "$RC" -ne 3 || -s "$OUT" ]] && break
    done
    check "[3d] 'health' desde una IP no autorizada se rechaza sin respuesta (código 3)" \
        "$([[ "$RC" -eq 3 && ! -s "$OUT" ]] && echo 0 || echo 1)"

    tcli denied-submit "$TCP_HOST" "$P3" echo no_autorizado
    {
        echo "# submit 'echo no_autorizado' desde una IP no autorizada"
        echo "rc=$RC"; echo "stdout: $(cat "$OUT")"; echo "stderr: $(cat "$ERR")"
    } >> "$RUN_DIR/acceso-denegado.txt"
    SUBMIT_RC=$RC
    sleep 1
    client list > "$RUN_DIR/denied-list.out" 2>&1
    check "[3e] El envío desde una IP no autorizada se rechaza y no crea ningún trabajo (código $SUBMIT_RC)" \
        "$([[ "$SUBMIT_RC" -eq 3 ]] && ! grep -q 'no_autorizado' "$RUN_DIR/denied-list.out" && echo 0 || echo 1)"

    seg_log > "$RUN_DIR/denied-daemon.log"
    {
        echo "# registro del daemon"; grep 'no autorizada' "$RUN_DIR/denied-daemon.log"
    } >> "$RUN_DIR/acceso-denegado.txt"
    check "[3f] daemon.log registra el rechazo por allow-list desde $TCP_HOST" \
        "$(grep -q "rechazada desde IP no autorizada $TCP_HOST " "$RUN_DIR/denied-daemon.log" && echo 0 || echo 1)"

    client health > "$RUN_DIR/denied-health-unix.out" 2>&1
    check "[3g] El daemon sigue operativo para el acceso local por Unix socket tras los rechazos" \
        "$(kill -0 "$DAEMON_PID" 2>/dev/null && health_is_ok "$(cat "$RUN_DIR/denied-health-unix.out")" && echo 0 || echo 1)"

# ══ 4. IP privada + allow-list que SÍ incluye al cliente (RF-20) ═════════════
    echo "" | tee -a "$LOG"
    echo "[4] Cliente dentro de la allow-list" | tee -a "$LOG"

    P4="$(pick_port)"
    restart_daemon --tcp-enabled true --tcp-host "$TCP_HOST" --tcp-port "$P4" --tcp-allowlist "$TCP_HOST"
    require_daemon_config "tcp_enabled=true" "tcp_host=$TCP_HOST" "tcp_port=$P4"

    check "[4a] El puerto $P4 escucha solo en $TCP_HOST (escucha en: $(listen_addrs "$P4"))" \
        "$([[ "$(listen_addrs "$P4")" == "$TCP_HOST:$P4" ]] && echo 0 || echo 1)"

    tcli allowed-health "$TCP_HOST" "$P4" health
    cp "$OUT" "$RUN_DIR/acceso-autorizado.txt"
    check "[4b] 'health' desde la IP autorizada responde status=active (código $RC)" \
        "$([[ "$RC" -eq 0 ]] && health_is_ok "$(cat "$OUT")" && echo 0 || echo 1)"

    tcli allowed-submit "$TCP_HOST" "$P4" echo autorizado_ok
    ALLOWED_ID="$(job_id "$(cat "$OUT")")"
    { echo "# submit"; cat "$OUT"; } >> "$RUN_DIR/acceso-autorizado.txt"
    check "[4c] El envío desde la IP autorizada se acepta (id: ${ALLOWED_ID:-ninguno}, código $RC)" \
        "$([[ "$RC" -eq 0 && -n "$ALLOWED_ID" ]] && grep -qE '^Job #[0-9]+ encolado correctamente$' "$OUT" && echo 0 || echo 1)"

    DONE=1
    for _ in $(seq 1 10); do
        tcli allowed-status "$TCP_HOST" "$P4" status "${ALLOWED_ID:-0}"
        grep -q '\[Succeeded' "$OUT" && { DONE=0; break; }
        sleep 1
    done
    { echo "# status"; cat "$OUT"; } >> "$RUN_DIR/acceso-autorizado.txt"
    check "[4d] El trabajo enviado desde la IP autorizada termina en Succeeded" "$DONE"

    seg_log > "$RUN_DIR/allowed-daemon.log"
    check "[4e] No hubo rechazos por allow-list con el cliente autorizado" \
        "$(grep -q 'rechazada desde IP no autorizada' "$RUN_DIR/allowed-daemon.log" && echo 1 || echo 0)"
fi

# ══ 5. Cliente remoto real (opcional) ════════════════════════════════════════
echo "" | tee -a "$LOG"
echo "[5] Cliente remoto" | tee -a "$LOG"

remote_phase() {
    if ! command -v ssh &>/dev/null; then
        block "[5] 'ssh' no disponible en el servidor"; return
    fi
    if ! ssh "${SSH_OPTS[@]}" "$REMOTE" true 2> "$RUN_DIR/ssh-check.err"; then
        block "[5] no hay acceso SSH sin contraseña a $REMOTE (ver ssh-check.err)"; return
    fi
    if ! ssh "${SSH_OPTS[@]}" "$REMOTE" "command -v $REMOTE_BIN" > "$RUN_DIR/remote-bin.txt" 2>&1; then
        block "[5] el cliente '$REMOTE_BIN' no existe en $REMOTE; defina TC011_REMOTE_BIN"; return
    fi
    local rhost
    rhost="$(ssh "${SSH_OPTS[@]}" "$REMOTE" hostname 2>/dev/null)"
    if [[ "$rhost" == "$(hostname)" ]]; then
        block "[5] el equipo remoto ($rhost) es este mismo equipo: no es una prueba remota"; return
    fi
    if [[ -z "$TCP_HOST" ]]; then
        block "[5] el servidor no tiene una IP privada (defina TC011_TCP_HOST)"; return
    fi
    CLIENT_IP="${TC011_CLIENT_IP:-}"
    if [[ -z "$CLIENT_IP" ]]; then
        CLIENT_IP="$(ssh "${SSH_OPTS[@]}" "$REMOTE" \
            "ip -4 route get $TCP_HOST 2>/dev/null | grep -oE 'src [0-9.]+' | cut -d' ' -f2" 2>/dev/null | head -1)"
    fi
    if [[ -z "$CLIENT_IP" ]]; then
        block "[5] no se pudo determinar la IP del cliente remoto; defina TC011_CLIENT_IP"; return
    fi
    if ! is_private_ip "$CLIENT_IP" || [[ "$CLIENT_IP" == "$TCP_HOST" || "$CLIENT_IP" == 127.* ]]; then
        block "[5] la IP del cliente ($CLIENT_IP) no es privada o coincide con la del servidor"; return
    fi
    local deny
    deny="$(pick_deny_ip)"
    {
        echo "remote_ssh=$REMOTE"; echo "remote_hostname=$rhost"
        echo "remote_bin=$(cat "$RUN_DIR/remote-bin.txt")"; echo "client_ip=$CLIENT_IP"
    } >> "$RUN_DIR/environment.txt"

    # 5a. Allow-list sin la IP del cliente remoto: rechazo.
    TCP_PORT="$(pick_port)"
    restart_daemon --tcp-enabled true --tcp-host "$TCP_HOST" --tcp-port "$TCP_PORT" --tcp-allowlist "$deny"
    rcli remote-denied health
    { echo "# health remoto con allow-list=$deny (cliente $CLIENT_IP)"; echo "rc=$RC"; cat "$OUT" "$ERR"; } > "$RUN_DIR/remoto-denegado.txt"
    local rc_denied=$RC
    sleep 1
    check "[5a] El cliente remoto ($CLIENT_IP) fuera de la allow-list es rechazado sin respuesta (código $rc_denied)" \
        "$([[ "$rc_denied" -eq 3 && ! -s "$RUN_DIR/remote-denied.out" ]] && echo 0 || echo 1)"
    check "[5b] daemon.log registra el rechazo por allow-list desde $CLIENT_IP" \
        "$(seg_log | grep -q "rechazada desde IP no autorizada $CLIENT_IP " && echo 0 || echo 1)"

    # 5c. Allow-list con la IP del cliente remoto: acceso.
    restart_daemon --tcp-enabled true --tcp-host "$TCP_HOST" --tcp-port "$TCP_PORT" --tcp-allowlist "$CLIENT_IP"
    rcli remote-allowed health
    { echo "# health remoto con allow-list=$CLIENT_IP"; echo "rc=$RC"; cat "$OUT" "$ERR"; } > "$RUN_DIR/remoto-autorizado.txt"
    check "[5c] El cliente remoto ($CLIENT_IP) dentro de la allow-list recibe 'health' status=active (código $RC)" \
        "$([[ "$RC" -eq 0 ]] && health_is_ok "$(cat "$OUT")" && echo 0 || echo 1)"
    check "[5d] Sin rechazos en daemon.log con el cliente remoto autorizado" \
        "$(seg_log | grep -q 'rechazada desde IP no autorizada' && echo 1 || echo 0)"
}

if [[ -n "$REMOTE" ]]; then
    remote_phase
else
    echo "[INFO] TC011_REMOTE_SSH no definida: se omite la fase con cliente remoto real (remote_mode=local)" | tee -a "$LOG"
fi

# ══ 6. Registro del daemon y duración ════════════════════════════════════════
echo "" | tee -a "$LOG"
echo "[6] daemon.log y duración" | tee -a "$LOG"

sed 's/\x1b\[[0-9;]*m//g' "$RUN_DIR/daemon.log" > "$RUN_DIR/daemon-clean.log"
check "[6a] daemon.log no contiene errores críticos (ERROR, panicked)" \
    "$(grep -qE 'ERROR|panicked' "$RUN_DIR/daemon-clean.log" && echo 1 || echo 0)"

ELAPSED=$(( $(date +%s) - CASE_START ))
echo "elapsed_s=$ELAPSED" >> "$RUN_DIR/environment.txt"
check "[6b] El caso se completó en menos de ${CASE_MAX_S} s (${ELAPSED} s)" \
    "$([[ "$ELAPSED" -lt "$CASE_MAX_S" ]] && echo 0 || echo 1)"

rm -f "${SOCKET%.sock}"-rej-*.sock "${SOCKET%.sock}-obs.sock"
finish_run
