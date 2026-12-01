#!/bin/bash
# verif/scripts/TC-015.sh
#
# TC-015 — Usabilidad documental: ayuda, códigos de salida y mensajes de error
#
# Prerrequisito: cargo build (desde la raíz del repositorio) y python3.
#
# Uso:
#   bash verif/scripts/TC-015.sh
#
# Códigos de salida del script: 0 = PASS, 1 = FAIL, 3 = BLOCKED.
#
# Requisitos evaluados (context/05, TC-015 → RF-17, RNF-21, RNF-23):
#   - RF-17  : el cliente ofrece ayuda de uso y códigos de salida adecuados para
#              éxito y error (A3-07: 0 éxito, 2 uso, 3 conexión, 4 rechazo del
#              servidor, 5 versión incompatible).
#   - RNF-21 : los mensajes de error indican operación, causa y acción sugerida.
#   - RNF-23 : la guía de usuario permite instalar, iniciar, enviar y consultar
#              un trabajo sin asistencia (inspección de docs/user-guide/README.md;
#              la prueba con una persona ajena es manual, ver TC-015.md).
#
# Formato de mensaje (ADR-06): línea JSON delimitada por \n
#     {"version":"<major>.<minor>","command":"<comando>"}
# La versión se lee de src/protocol.rs (proto_version en lib/common.sh).
#
# El código 5 no se puede provocar con el cliente oficial contra el daemon real
# (el cliente siempre envía su propia versión). Se verifica en dos pasos:
#   1) el daemon real responde "Error de protocolo: Versión ..." a un mensaje con
#      versión incompatible (sonda net_probe.py);
#   2) esa misma respuesta, servida por un servidor falso (net_fake_server.py),
#      hace que el cliente termine con código 5.
#
# Resultados en:
#   verif/results/TC-015/<AAAAMMDD-HHMMSS-PID>/

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

PROBE_PY="$SCRIPT_DIR/lib/net_probe.py"
FAKE_PY="$SCRIPT_DIR/lib/net_fake_server.py"
GUIDE="$REPO_ROOT/docs/user-guide/README.md"
TCP_HOST="127.0.0.1"

setup_run_env "TC-015"

if ! command -v python3 &>/dev/null; then
    block "python3 no disponible; no se pueden usar la sonda ni el servidor falso"
    finish_run
fi

PROTO_VER="$(proto_version)" || {
    block "no se pudo leer la versión del protocolo de src/protocol.rs"
    finish_run
}

# El entorno exterior no debe alterar la resolución de transporte del cliente.
unset SPEEDYG_HOST SPEEDYG_PORT SPEEDYG_TIMEOUT_MS

free_port() {
    python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'
}

TCP_PORT="$(free_port)"    # listener TCP del daemon bajo prueba
DEAD_PORT="$(free_port)"   # puerto en el que nadie escucha
FAKE_PORT="$(free_port)"   # servidor falso
if [[ -z "$TCP_PORT" || -z "$DEAD_PORT" || -z "$FAKE_PORT" ]]; then
    block "no se pudieron obtener puertos TCP libres"
    finish_run
fi
NO_SOCK="/tmp/speedyg-TC015-no-existe-$$.sock"

{
    echo "proto_version=$PROTO_VER"
    echo "tcp_addr=$TCP_HOST:$TCP_PORT"
    echo "dead_port=$DEAD_PORT"
    echo "fake_port=$FAKE_PORT"
    echo "guide=$GUIDE"
} >> "$RUN_DIR/environment.txt"

: > "$RUN_DIR/exits.txt"

# ── Helpers ──────────────────────────────────────────────────────────────────
# cli <nombre> <args...>
# Ejecuta el cliente; deja stdout en <nombre>.out, stderr en <nombre>.err, el
# código de salida en $RC y la duración en milisegundos en $MS.
cli() {
    local name="$1"; shift
    local t0 t1
    t0=$(date +%s%N)
    timeout 30 "$CLIENT_BIN" "$@" > "$RUN_DIR/$name.out" 2> "$RUN_DIR/$name.err"
    RC=$?
    t1=$(date +%s%N)
    MS=$(( (t1 - t0) / 1000000 ))
    OUT="$RUN_DIR/$name.out"
    ERR="$RUN_DIR/$name.err"
    echo "$name: rc=$RC ms=$MS args=$*" >> "$RUN_DIR/exits.txt"
}

# cli_env <nombre> <VAR=valor ...> -- <args...>
cli_env() {
    local name="$1"; shift
    local -a envs=()
    while [[ "$1" != "--" ]]; do envs+=("$1"); shift; done
    shift
    local t0 t1
    t0=$(date +%s%N)
    env "${envs[@]}" timeout 30 "$CLIENT_BIN" "$@" > "$RUN_DIR/$name.out" 2> "$RUN_DIR/$name.err"
    RC=$?
    t1=$(date +%s%N)
    MS=$(( (t1 - t0) / 1000000 ))
    OUT="$RUN_DIR/$name.out"
    ERR="$RUN_DIR/$name.err"
    echo "$name: rc=$RC ms=$MS env=${envs[*]} args=$*" >> "$RUN_DIR/exits.txt"
}

# Un error del cliente va a stderr y no deja nada en stdout.
stdout_empty() { [[ ! -s "$1" ]]; }

# RNF-21: el mensaje de error indica una acción sugerida.
has_action() {
    grep -qiE 'acci[oó]n sugerida|usa |consulta |ejecute|verifique|indique|inicie|revise|especifique|espera' "$1"
}

# Servidor falso en segundo plano: start_fake <nombre> <args de net_fake_server...>
# Espera a que esté escuchando. Deja el PID en $FAKE_PID; la solicitud recibida
# queda en fake-<nombre>.req.
start_fake() {
    local name="$1"; shift
    rm -f "$RUN_DIR/fake-$name.ready"
    python3 "$FAKE_PY" --tcp "$TCP_HOST:$FAKE_PORT" "$@" --ready-file "$RUN_DIR/fake-$name.ready" \
        > "$RUN_DIR/fake-$name.req" 2> "$RUN_DIR/fake-$name.meta" &
    FAKE_PID=$!
    local i=0
    while [[ ! -e "$RUN_DIR/fake-$name.ready" && $i -lt 50 ]]; do sleep 0.1; i=$((i + 1)); done
}
wait_fake() { wait "$FAKE_PID" 2>/dev/null || true; }

wait_tcp() {   # wait_tcp <host> <puerto> <segundos>
    local i=0
    while [[ $i -lt $3 ]]; do
        timeout 2 bash -c "exec 3<>/dev/tcp/$1/$2" 2>/dev/null && return 0
        sleep 1; i=$((i + 1))
    done
    return 1
}

job_id() { grep -oE 'Job #[0-9]+' <<< "$1" | head -1 | grep -oE '[0-9]+'; }

# Envía un mensaje JSON crudo al daemon por Unix socket con la sonda.
raw_probe() {   # raw_probe <nombre> <versión> <comando>
    printf '{"version":"%s","command":"%s"}\n' "$2" "$3" > "$RUN_DIR/$1.req"
    python3 "$PROBE_PY" --socket "$SOCKET" --payload-file "$RUN_DIR/$1.req" --eof --idle 3 \
        > "$RUN_DIR/$1.resp" 2> "$RUN_DIR/$1.meta"
}

require_binaries

# ══ A. Ayuda de uso (RF-17) ══════════════════════════════════════════════════
# La ayuda no necesita daemon: se ejecuta contra un socket que no existe.
echo "" | tee -a "$LOG"
echo "[A] Ayuda de uso" | tee -a "$LOG"

cli help-cmd --socket "$NO_SOCK" help
RC_HELP_CMD=$RC; cp "$OUT" "$RUN_DIR/help.txt"
check "[A1] 'speedyg help' termina con código 0 sin necesitar el daemon (código: $RC_HELP_CMD)" \
    "$([[ "$RC_HELP_CMD" -eq 0 ]] && echo 0 || echo 1)"

cli help-long --socket "$NO_SOCK" --help
RC_HL=$RC
cli help-short --socket "$NO_SOCK" -h
RC_HS=$RC
check "[A2] '--help' y '-h' terminan con código 0 (códigos: $RC_HL, $RC_HS)" \
    "$([[ "$RC_HL" -eq 0 && "$RC_HS" -eq 0 ]] && echo 0 || echo 1)"
check "[A3] 'help', '--help' y '-h' muestran el mismo texto" \
    "$(cmp -s "$RUN_DIR/help-cmd.out" "$RUN_DIR/help-long.out" && cmp -s "$RUN_DIR/help-cmd.out" "$RUN_DIR/help-short.out" && echo 0 || echo 1)"
check "[A4] La ayuda sale por stdout y no escribe nada en stderr" \
    "$([[ -s "$RUN_DIR/help-cmd.out" ]] && stdout_empty "$RUN_DIR/help-cmd.err" && echo 0 || echo 1)"

HELP="$RUN_DIR/help.txt"
for opt in '--host' '--port' '--socket' '--timeout-ms'; do
    check "[A5] La ayuda documenta la opción $opt" \
        "$(grep -qF -- "$opt" "$HELP" && echo 0 || echo 1)"
done
for var in SPEEDYG_HOST SPEEDYG_PORT SPEEDYG_SOCKET SPEEDYG_TIMEOUT_MS; do
    check "[A6] La ayuda documenta la variable de entorno $var" \
        "$(grep -qF "$var" "$HELP" && echo 0 || echo 1)"
done
for c in health status cancel list; do
    check "[A7] La ayuda describe el comando '$c'" \
        "$(grep -qE "^\s*$c\b" "$HELP" && echo 0 || echo 1)"
done
for code in 0 2 3 4 5; do
    check "[A8] La ayuda documenta el código de salida $code" \
        "$(grep -qE "^\s*$code\s{2,}\S" "$HELP" && echo 0 || echo 1)"
done

# ══ B. Código 0: éxito (RF-17) ═══════════════════════════════════════════════
echo "" | tee -a "$LOG"
echo "[B] Código de salida 0" | tee -a "$LOG"

# Daemon bajo prueba: Unix socket + TCP en loopback. Capacidad mínima (1 + 1) para
# poder saturar la cola en el bloque E.
start_daemon --max-current 1 --queue-cap 1 \
    --tcp-enabled true --tcp-host "$TCP_HOST" --tcp-port "$TCP_PORT"
wait_tcp "$TCP_HOST" "$TCP_PORT" 10 || true

cli ok-health --socket "$SOCKET" health
check "[B1] 'health' por Unix socket termina con código 0 (código: $RC)" \
    "$([[ "$RC" -eq 0 ]] && echo 0 || echo 1)"
check "[B1] La respuesta va por stdout (status=active) y stderr queda vacío" \
    "$(health_is_ok "$(cat "$OUT")" && stdout_empty "$ERR" && echo 0 || echo 1)"

cli ok-job --socket "$SOCKET" echo codigo_cero
OK_ID="$(job_id "$(cat "$OUT")")"
check "[B2] Enviar un trabajo termina con código 0 y devuelve su ID (código: $RC, id: ${OK_ID:-ninguno})" \
    "$([[ "$RC" -eq 0 && -n "$OK_ID" ]] && echo 0 || echo 1)"
wait_job_state "${OK_ID:-0}" "Succeeded" 10 || true

cli ok-status --socket "$SOCKET" status "${OK_ID:-0}"
check "[B3] 'status <id>' de un trabajo existente termina con código 0 (código: $RC)" \
    "$([[ "$RC" -eq 0 ]] && echo 0 || echo 1)"

# Un programa que falla NO es un error del cliente: el cliente informó bien.
cli ok-false --socket "$SOCKET" false
FALSE_ID="$(job_id "$(cat "$OUT")")"
check "[B4] Enviar un trabajo que luego falla ('false') sigue siendo código 0 (código: $RC)" \
    "$([[ "$RC" -eq 0 && -n "$FALSE_ID" ]] && echo 0 || echo 1)"
wait_job_state "${FALSE_ID:-0}" "Failed" 10 || true
cli ok-status-failed --socket "$SOCKET" status "${FALSE_ID:-0}"
check "[B4] 'status' de un trabajo Failed también termina con código 0 (código: $RC)" \
    "$([[ "$RC" -eq 0 ]] && echo 0 || echo 1)"

cli ok-list --socket "$SOCKET" list
check "[B5] 'list' termina con código 0 (código: $RC)" \
    "$([[ "$RC" -eq 0 ]] && echo 0 || echo 1)"

# Resolución de transporte (A3-07). SPEEDYG_SOCKET apunta a un socket inexistente
# para que solo TCP pueda atender la solicitud.
cli_env ok-env-tcp SPEEDYG_SOCKET="$NO_SOCK" SPEEDYG_HOST="$TCP_HOST" SPEEDYG_PORT="$TCP_PORT" -- health
check "[B6] SPEEDYG_HOST/SPEEDYG_PORT seleccionan TCP: código 0 y status=active (código: $RC)" \
    "$([[ "$RC" -eq 0 ]] && health_is_ok "$(cat "$OUT")" && echo 0 || echo 1)"
cli_env ok-flag-over-env SPEEDYG_SOCKET="$NO_SOCK" SPEEDYG_HOST="$TCP_HOST" SPEEDYG_PORT="$DEAD_PORT" -- \
    --port "$TCP_PORT" health
check "[B7] --port prevalece sobre SPEEDYG_PORT (puerto de entorno sin servicio): código 0 (código: $RC)" \
    "$([[ "$RC" -eq 0 ]] && health_is_ok "$(cat "$OUT")" && echo 0 || echo 1)"
cli ok-flag-tcp --socket "$NO_SOCK" --host "$TCP_HOST" --port "$TCP_PORT" health
check "[B8] --host/--port por la línea de comandos: código 0 (código: $RC)" \
    "$([[ "$RC" -eq 0 ]] && health_is_ok "$(cat "$OUT")" && echo 0 || echo 1)"

# Las opciones del cliente solo se leen ANTES del comando: lo que sigue al comando
# es parte del comando y no cambia su semántica.
cli ok-flag-in-cmd --socket "$SOCKET" echo --port 1
FLAG_ID="$(job_id "$(cat "$OUT")")"
check "[B9] 'echo --port 1' se envía como trabajo (la opción tras el comando no se interpreta): código 0, id ${FLAG_ID:-ninguno}" \
    "$([[ "$RC" -eq 0 && -n "$FLAG_ID" ]] && echo 0 || echo 1)"
wait_job_state "${FLAG_ID:-0}" "Succeeded" 10 || true

# ══ C. Código 2: error de uso (RF-17, RNF-21) ════════════════════════════════
echo "" | tee -a "$LOG"
echo "[C] Código de salida 2" | tee -a "$LOG"

usage_case() {   # usage_case <id> <descripción> <nombre> <args...>
    local id="$1" desc="$2" name="$3"; shift 3
    cli "$name" "$@"
    check "[$id] $desc: código 2 (obtenido $RC)" "$([[ "$RC" -eq 2 ]] && echo 0 || echo 1)"
    check "[$id] $desc: stdout vacío y el error indica una acción sugerida (RNF-21)" \
        "$(stdout_empty "$OUT" && has_action "$ERR" && echo 0 || echo 1)"
}

usage_case C1 "Sin comando" use-nocmd --socket "$SOCKET"
usage_case C2 "--port no numérico" use-port-abc --port abc health
usage_case C3 "--port fuera de rango (70000)" use-port-big --port 70000 health
usage_case C4 "--port sin valor" use-port-missing --port
usage_case C5 "--host sin valor" use-host-missing --host
usage_case C6 "--timeout-ms no numérico" use-to-abc --timeout-ms abc health
usage_case C7 "--timeout-ms igual a 0" use-to-zero --timeout-ms 0 health
usage_case C8 "--socket sin valor" use-sock-missing --socket

cli_env use-env-port SPEEDYG_PORT=abc -- health
check "[C9] SPEEDYG_PORT inválido: código 2 (obtenido $RC) y el error nombra la variable" \
    "$([[ "$RC" -eq 2 ]] && grep -q 'SPEEDYG_PORT' "$ERR" && echo 0 || echo 1)"
cli_env use-env-to SPEEDYG_TIMEOUT_MS=0 -- health
check "[C10] SPEEDYG_TIMEOUT_MS inválido: código 2 (obtenido $RC) y el error nombra la variable" \
    "$([[ "$RC" -eq 2 ]] && grep -q 'SPEEDYG_TIMEOUT_MS' "$ERR" && echo 0 || echo 1)"

check "[C11] Los errores de uso no llegaron al daemon: sigue activo" \
    "$(health_is_ok "$(client health 2>&1)" && echo 0 || echo 1)"

# ══ D. Código 3: conexión, timeout o servidor inalcanzable (RF-17, RNF-21) ═══
echo "" | tee -a "$LOG"
echo "[D] Código de salida 3" | tee -a "$LOG"

conn_case() {   # conn_case <id> <descripción> <nombre> <args...>   (RC ya = 3 esperado)
    local id="$1" desc="$2" name="$3"; shift 3
    cli "$name" "$@"
    check "[$id] $desc: código 3 (obtenido $RC)" "$([[ "$RC" -eq 3 ]] && echo 0 || echo 1)"
    check "[$id] $desc: stdout vacío y el error indica causa y acción sugerida (RNF-21)" \
        "$(stdout_empty "$OUT" && grep -qi 'conexi' "$ERR" && has_action "$ERR" && echo 0 || echo 1)"
}

conn_case D1 "Socket Unix inexistente" conn-nosock --socket "$NO_SOCK" health
conn_case D2 "Puerto TCP sin servicio ($DEAD_PORT)" conn-dead --host "$TCP_HOST" --port "$DEAD_PORT" health

# Servidor que acepta y no responde: el cliente debe respetar --timeout-ms.
start_fake silent --mode silent --hold 4
cli conn-timeout --host "$TCP_HOST" --port "$FAKE_PORT" --timeout-ms 600 health
wait_fake
check "[D3] Servidor que no responde: código 3 (obtenido $RC)" "$([[ "$RC" -eq 3 ]] && echo 0 || echo 1)"
check "[D3] El error menciona el timeout y la espera respetó --timeout-ms 600 (duración: ${MS} ms)" \
    "$(grep -qi 'timeout' "$ERR" && [[ "$MS" -ge 400 && "$MS" -lt 3500 ]] && echo 0 || echo 1)"
check "[D3] stdout vacío y el error nombra la operación (RNF-21)" \
    "$(stdout_empty "$OUT" && grep -qi 'esperando respuesta\|conexi' "$ERR" && echo 0 || echo 1)"

# Mismo caso con la variable de entorno.
start_fake silent2 --mode silent --hold 4
cli_env conn-timeout-env SPEEDYG_TIMEOUT_MS=600 -- --host "$TCP_HOST" --port "$FAKE_PORT" health
wait_fake
check "[D4] SPEEDYG_TIMEOUT_MS=600 se respeta: código 3 en ${MS} ms (código: $RC)" \
    "$([[ "$RC" -eq 3 && "$MS" -ge 400 && "$MS" -lt 3500 ]] && echo 0 || echo 1)"

# Servidor que cierra sin responder (p. ej. IP fuera de la allow-list).
start_fake close --mode close
cli conn-closed --host "$TCP_HOST" --port "$FAKE_PORT" health
wait_fake
check "[D5] Servidor que cierra sin responder: código 3 (obtenido $RC)" \
    "$([[ "$RC" -eq 3 ]] && echo 0 || echo 1)"
# El cierre inmediato puede detectarse al escribir o al leer; ambos son código 3.
check "[D5] El error indica la causa y una acción sugerida (RNF-21)" \
    "$(stdout_empty "$OUT" && grep -qi 'conexi' "$ERR" && has_action "$ERR" && echo 0 || echo 1)"

# ══ E. Código 4: solicitud rechazada por el servidor (RF-17, RNF-21) ═════════
echo "" | tee -a "$LOG"
echo "[E] Código de salida 4" | tee -a "$LOG"

rejected_case() {   # rejected_case <id> <descripción> <patrón-causa> <nombre> <args...>
    local id="$1" desc="$2" cause="$3" name="$4"; shift 4
    cli "$name" --socket "$SOCKET" "$@"
    check "[$id] $desc: código 4 (obtenido $RC)" "$([[ "$RC" -eq 4 ]] && echo 0 || echo 1)"
    check "[$id] $desc: el rechazo sale por stderr, stdout vacío, y nombra la causa" \
        "$(stdout_empty "$OUT" && grep -qiE "$cause" "$ERR" && echo 0 || echo 1)"
}

rejected_case E1 "'status' de un ID inexistente" 'no encontrado' rej-status status 999999
rejected_case E2 "'cancel' de un ID inexistente" 'no encontrado' rej-cancel-nf cancel 999999
check "[E2] El rechazo de 'cancel' sugiere una acción (RNF-21)" "$(has_action "$ERR" && echo 0 || echo 1)"
rejected_case E3 "'cancel' de un trabajo ya terminado" 'terminado|termin' rej-cancel-done cancel "${OK_ID:-0}"
check "[E3] El rechazo sugiere consultar el estado (RNF-21)" "$(has_action "$ERR" && echo 0 || echo 1)"
rejected_case E4 "'status' con un argumento inválido" 'status' rej-status-bad status no_es_estado
rejected_case E5 "'cancel' sin ID" 'cancel' rej-cancel-noid cancel
rejected_case E6 "'health' con argumentos" 'health' rej-health-args health sobra

# Cola llena: 1 trabajo en ejecución + 1 en cola (capacidad 1) + 1 rechazado.
cli sat-run --socket "$SOCKET" sleep 30
SAT_RUN="$(job_id "$(cat "$OUT")")"
wait_job_state "${SAT_RUN:-0}" "Running" 10 || true
cli sat-queue --socket "$SOCKET" sleep 31
SAT_QUE="$(job_id "$(cat "$OUT")")"
check "[E7] Se aceptan 1 trabajo en ejecución (#${SAT_RUN:-?}) y 1 en cola (#${SAT_QUE:-?})" \
    "$([[ -n "$SAT_RUN" && -n "$SAT_QUE" ]] && echo 0 || echo 1)"
rejected_case E8 "Cola llena" 'cola' sat-full sleep 32
check "[E8] El rechazo por cola llena nombra la operación (sleep), la capacidad y qué hacer (RNF-21)" \
    "$(grep -qi 'sleep' "$ERR" && grep -qi 'capacidad' "$ERR" && has_action "$ERR" && echo 0 || echo 1)"
cli sat-clean-q --socket "$SOCKET" cancel "${SAT_QUE:-0}"
cli sat-clean-r --socket "$SOCKET" cancel "${SAT_RUN:-0}"

check "[E9] El daemon sigue activo tras los rechazos" \
    "$(health_is_ok "$(client health 2>&1)" && echo 0 || echo 1)"

# ══ F. Código 5: versión de protocolo incompatible (RF-17) ═══════════════════
echo "" | tee -a "$LOG"
echo "[F] Código de salida 5" | tee -a "$LOG"

# F1-F2: el daemon real rechaza versiones incompatibles con "Error de protocolo: Versión ...".
raw_probe ver-major 2.0 health
check "[F1] El daemon rechaza la versión mayor 2.0 con 'Error de protocolo: Versión mayor'" \
    "$(grep -q 'Error de protocolo: Versión mayor' "$RUN_DIR/ver-major.resp" && echo 0 || echo 1)"
raw_probe ver-minor 1.99 health
check "[F2] El daemon rechaza la versión menor 1.99 con 'Error de protocolo: Versión menor'" \
    "$(grep -q 'Error de protocolo: Versión menor' "$RUN_DIR/ver-minor.resp" && echo 0 || echo 1)"

# F3: ese mismo rechazo, servido por un servidor falso, produce el código 5 en el cliente.
start_fake ver-major --mode reply \
    --reply-text "$(cat "$RUN_DIR/ver-major.resp")"
cli ver-client-major --host "$TCP_HOST" --port "$FAKE_PORT" health
wait_fake
check "[F3] Rechazo por versión mayor: el cliente termina con código 5 (obtenido $RC)" \
    "$([[ "$RC" -eq 5 ]] && echo 0 || echo 1)"
check "[F3] El rechazo sale por stderr y stdout queda vacío" \
    "$(stdout_empty "$OUT" && grep -q 'Versión mayor' "$ERR" && echo 0 || echo 1)"
check "[F3] El cliente envió su versión de protocolo vigente ($PROTO_VER) en un mensaje JSON" \
    "$(grep -qF "\"version\":\"$PROTO_VER\"" "$RUN_DIR/fake-ver-major.req" && grep -qF '"command":"health"' "$RUN_DIR/fake-ver-major.req" && echo 0 || echo 1)"

start_fake ver-minor --mode reply \
    --reply-text "$(cat "$RUN_DIR/ver-minor.resp")"
cli ver-client-minor --host "$TCP_HOST" --port "$FAKE_PORT" health
wait_fake
check "[F4] Rechazo por versión menor: el cliente termina con código 5 (obtenido $RC)" \
    "$([[ "$RC" -eq 5 ]] && echo 0 || echo 1)"

# F5: un error de protocolo que NO es de versión es un rechazo normal (código 4).
printf 'basura\n' > "$RUN_DIR/proto-bad.req"
python3 "$PROBE_PY" --socket "$SOCKET" --payload-file "$RUN_DIR/proto-bad.req" --eof --idle 3 \
    > "$RUN_DIR/proto-bad.resp" 2> "$RUN_DIR/proto-bad.meta"
start_fake proto-bad --mode reply --reply-text "$(cat "$RUN_DIR/proto-bad.resp")"
cli proto-client-bad --host "$TCP_HOST" --port "$FAKE_PORT" health
wait_fake
check "[F5] Error de protocolo que no es de versión (mensaje mal formado): código 4, no 5 (obtenido $RC)" \
    "$(grep -q 'Error de protocolo' "$RUN_DIR/proto-bad.resp" && [[ "$RC" -eq 4 ]] && echo 0 || echo 1)"

# F6: la salida de un trabajo que contiene la palabra "Error" no altera el código.
start_fake out-error --mode reply \
    --reply-text "Job #1: echo [Succeeded] (exit code: 0)"$'\n'"Error: texto impreso por el trabajo"$'\n'
cli out-error-client --host "$TCP_HOST" --port "$FAKE_PORT" status 1
wait_fake
check "[F6] 'Error' en una línea posterior a la primera no cambia el código de salida (obtenido $RC)" \
    "$([[ "$RC" -eq 0 ]] && echo 0 || echo 1)"

# ══ G. Guía de usuario (RNF-23, inspección + reproducción) ═══════════════════
echo "" | tee -a "$LOG"
echo "[G] Guía de usuario" | tee -a "$LOG"

if [[ ! -f "$GUIDE" ]]; then
    check "[G0] Existe la guía de usuario ($GUIDE)" 1
else
    check "[G0] Existe la guía de usuario" 0
    for pat in 'cargo build' 'speedyG$' 'speedyg health' 'speedyg echo' 'speedyg status' 'speedyg list' 'speedyg cancel' 'speedyg help'; do
        check "[G1] La guía cubre el paso: $pat" \
            "$(grep -qE "$pat" "$GUIDE" && echo 0 || echo 1)"
    done
    for st in Queued Running Succeeded Failed Canceled Interrupted; do
        check "[G2] La guía documenta el estado $st" \
            "$(grep -qE "\`$st\`" "$GUIDE" && echo 0 || echo 1)"
    done
    check "[G3] La guía explica los mensajes de error y qué hacer (tabla de mensajes)" \
        "$(grep -qiE 'Mensajes y su significado' "$GUIDE" && grep -qiE 'Qué hacer' "$GUIDE" && echo 0 || echo 1)"
    check "[G4] La guía documenta la conexión remota (tcp_host, tcp_port, tcp_allowlist)" \
        "$(grep -q 'tcp_host' "$GUIDE" && grep -q 'tcp_port' "$GUIDE" && grep -q 'tcp_allowlist' "$GUIDE" && echo 0 || echo 1)"
    if grep -qE '^\| Persona \| [^ |]' "$GUIDE"; then
        check "[G5] La guía registra la prueba con una persona ajena y su resultado (RNF-23)" \
            "$(grep -qE '^\| ¿Instaló.*\| (Sí|Si) ' "$GUIDE" && echo 0 || echo 1)"
    else
        block "[G5] La guía no registra la prueba con una persona ajena (RNF-23; es una comprobación manual)"
    fi
fi

# Las respuestas descritas por la guía coinciden con las reales (reproducción de §3-§7).
cli g-health --socket "$SOCKET" health
check "[G6] 'speedyg health': la primera línea es status=active y siguen service_version, uptime_seconds, running, queued, queue_capacity" \
    "$([[ "$(head -1 "$OUT")" == "status=active" ]] && grep -q '^service_version=' "$OUT" && grep -q '^uptime_seconds=' "$OUT" \
        && grep -q '^running=' "$OUT" && grep -q '^queued=' "$OUT" && grep -q '^queue_capacity=' "$OUT" && echo 0 || echo 1)"
cli g-echo --socket "$SOCKET" echo hola
check "[G7] 'speedyg echo hola' responde 'Job #N encolado correctamente'" \
    "$(grep -qE '^Job #[0-9]+ encolado correctamente$' "$OUT" && echo 0 || echo 1)"
G_ID="$(job_id "$(cat "$OUT")")"
wait_job_state "${G_ID:-0}" "Succeeded" 10 || true
cli g-status --socket "$SOCKET" status "${G_ID:-0}"
check "[G8] 'speedyg status N' muestra 'Job #N: <comando> [<Estado>]' (con '(exit code: 0)' al terminar)" \
    "$(grep -qE "^Job #${G_ID:-0}: echo hola \[Succeeded\]" "$OUT" && grep -q 'exit code: 0' "$OUT" && echo 0 || echo 1)"

finish_run
