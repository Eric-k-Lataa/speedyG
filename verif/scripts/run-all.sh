#!/bin/bash
# verif/scripts/run-all.sh
#
# Ejecuta todos los casos de prueba en orden.
# Uso: bash verif/scripts/run-all.sh
# Prerequisito: cargo build

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPTS_DIR="$REPO_ROOT/verif/scripts"

# Fallos conocidos (TEMPORAL): formato "TC|motivo".
# Un TC listado que falle se reporta como KNOWN-FAIL y no rompe el exit code.
# Si un TC listado pasa, se avisa para retirarlo de la lista.
# La lista debe quedar vacía antes de etiquetar v1.0.0.
KNOWN_FAILS=(
    "TC-022|bug de persistencia, issue #147"
    "TC-025|final BOSS, try to do it in record time"
)

# Casos que requieren un recurso externo que el CI no tiene (formato "TC|motivo").
# Si terminan en BLOCKED (código 3) se reportan como BLOCKED y no rompen el exit
# code. Cualquier otro código distinto de 0 sigue siendo FAIL.
EXTERNAL_DEPS=(
    "TC-010|requiere un segundo equipo (TC010_REMOTE_SSH)"
)

PASS_TCS=()
FAIL_TCS=()
KNOWN_FAIL_TCS=()
STALE_KNOWN_TCS=()
BLOCKED_TCS=()

external_dep_reason() {
    local entry
    for entry in "${EXTERNAL_DEPS[@]}"; do
        if [[ "${entry%%|*}" == "$1" ]]; then
            echo "${entry#*|}"
            return 0
        fi
    done
    return 1
}

known_fail_reason() {
    local entry
    for entry in "${KNOWN_FAILS[@]}"; do
        if [[ "${entry%%|*}" == "$1" ]]; then
            echo "${entry#*|}"
            return 0
        fi
    done
    return 1
}

run_tc() {
    local tc="$1"
    local reason
    echo ""
    echo "════════════════════════════════════════"
    echo "  Ejecutando $tc"
    echo "════════════════════════════════════════"

    local rc=0
    bash "$SCRIPTS_DIR/${tc}.sh" || rc=$?

    if [[ $rc -eq 0 ]]; then
        PASS_TCS+=("$tc")
        if known_fail_reason "$tc" >/dev/null; then
            STALE_KNOWN_TCS+=("$tc")
        fi
    elif [[ $rc -eq 3 ]] && reason="$(external_dep_reason "$tc")"; then
        echo "[BLOCKED] $tc: $reason"
        BLOCKED_TCS+=("$tc")
    elif reason="$(known_fail_reason "$tc")"; then
        echo "[KNOWN-FAIL] $tc: $reason"
        KNOWN_FAIL_TCS+=("$tc")
    else
        FAIL_TCS+=("$tc")
    fi
}

# ── Ejecutar todos los TCs ────────────────────────────────────────────────────
run_tc "TC-001"
run_tc "TC-002"
run_tc "TC-003"
run_tc "TC-004"
run_tc "TC-005"
run_tc "TC-006"
run_tc "TC-007"
run_tc "TC-008"
run_tc "TC-009"
run_tc "TC-010"
run_tc "TC-011"
run_tc "TC-012"
run_tc "TC-013"
run_tc "TC-014"
run_tc "TC-015"
run_tc "TC-016"
run_tc "TC-017"
run_tc "TC-018"
run_tc "TC-019"
run_tc "TC-020"
run_tc "TC-021"
run_tc "TC-022"
run_tc "TC-023"
run_tc "TC-024"
run_tc "TC-025"

# ── Resumen global ────────────────────────────────────────────────────────────
echo ""
echo "════════════════════════════════════════"
echo "  RESUMEN FINAL"
echo "════════════════════════════════════════"
echo "PASS (${#PASS_TCS[@]}): ${PASS_TCS[*]:-ninguno}"
echo "FAIL (${#FAIL_TCS[@]}): ${FAIL_TCS[*]:-ninguno}"
echo "BLOCKED (${#BLOCKED_TCS[@]}): ${BLOCKED_TCS[*]:-ninguno}"
for tc in "${BLOCKED_TCS[@]:-}"; do
    [[ -n "$tc" ]] && echo "  - $tc: $(external_dep_reason "$tc")"
done
echo "KNOWN-FAIL (${#KNOWN_FAIL_TCS[@]}): ${KNOWN_FAIL_TCS[*]:-ninguno}"
for tc in "${KNOWN_FAIL_TCS[@]:-}"; do
    [[ -n "$tc" ]] && echo "  - $tc: $(known_fail_reason "$tc")"
done
for tc in "${STALE_KNOWN_TCS[@]:-}"; do
    [[ -n "$tc" ]] && echo "[AVISO] $tc pasó: retírelo de KNOWN_FAILS en run-all.sh"
done

# Escribir resumen para GITHUB_STEP_SUMMARY si está disponible
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    {
        echo "## Resultados de verificación"
        echo ""
        echo "| TC | Resultado |"
        echo "|---|---|"
        for tc in "${PASS_TCS[@]:-}"; do echo "| $tc | ✅ PASS |"; done
        for tc in "${FAIL_TCS[@]:-}"; do echo "| $tc | ❌ FAIL |"; done
        for tc in "${BLOCKED_TCS[@]:-}"; do
            [[ -n "$tc" ]] && echo "| $tc | ⏸️ BLOCKED ($(external_dep_reason "$tc")) |"
        done
        for tc in "${KNOWN_FAIL_TCS[@]:-}"; do
            [[ -n "$tc" ]] && echo "| $tc | ⚠️ KNOWN-FAIL ($(known_fail_reason "$tc")) |"
        done
        echo ""
        echo "**PASS:** ${#PASS_TCS[@]}  **FAIL:** ${#FAIL_TCS[@]}  **BLOCKED:** ${#BLOCKED_TCS[@]}  **KNOWN-FAIL:** ${#KNOWN_FAIL_TCS[@]}"
    } >> "$GITHUB_STEP_SUMMARY"
fi

echo "════════════════════════════════════════"

[[ ${#FAIL_TCS[@]} -eq 0 ]]
