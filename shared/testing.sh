#!/usr/bin/env bash
# Comprobaciones y evidencia para los scripts de pruebas. No se ejecuta directamente.
# Requiere shared/common.sh.
set -Eeuo pipefail

REPORT=""
FAILED=0

start_test() {
  log "$1"
  REPORT=""
  FAILED=0
}

note() { REPORT+="$*"$'\n'; }

# check <descripción> <esperado> <obtenido>
check() {
  local mark="OK   "
  if [[ "$2" != "$3" ]]; then
    mark="FALLA"
    FAILED=$((FAILED + 1))
  fi
  note "$mark | $1 | esperado: $2 | obtenido: $3"
}

print_report() { printf '%s' "$REPORT"; }

# finish_test <bloque>: solo guarda evidencia si todo salió como se esperaba
finish_test() {
  if ((FAILED > 0)); then
    print_report
    die "$FAILED comprobación(es) fallaron en $1. No se guardó evidencia de este bloque."
  fi
  save_evidence "$1" print_report
}
