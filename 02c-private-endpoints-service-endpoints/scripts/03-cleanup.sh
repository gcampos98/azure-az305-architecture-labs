#!/usr/bin/env bash
# Elimina el Laboratorio 02C y verifica el resultado.
# Uso: ./scripts/03-cleanup.sh [--yes | --verify]
# shellcheck source=00-common.sh
source "$(dirname "${BASH_SOURCE[0]}")/00-common.sh"

: "${DEL_POLLS:=40}"
: "${DEL_WAIT:=30}"

MODE="${1:-}"
case "$MODE" in ""|--yes|--verify) ;; *) die "Uso: $0 [--yes | --verify]" ;; esac

require_login
load_config
recover_suffix "$RG"

if [[ "$MODE" != "--verify" ]]; then
  confirm_delete "$MODE" "$RG"
  if own_rg "$RG"; then
    log "1. Grupo de recursos (VM, red, private endpoints, DNS privado, SQL y Storage)"
    az group delete -n "$RG" --yes --no-wait || fail "No se pudo solicitar el borrado de $RG."
  fi
fi

log "2. Verificación"
group_gone() { pending_groups "$RG"; ((${#PENDING[@]} == 0)); }
if [[ "$MODE" == "--verify" ]]; then
  pending_groups "$RG"
else
  wait_until "borrado de $RG" "$DEL_POLLS" "$DEL_WAIT" group_gone || true
fi
for rg in "${PENDING[@]}"; do fail "El grupo $rg todavía existe: puede seguir generando costo."; done

if ((FAILURES > 0)); then
  die "Limpieza INCOMPLETA ($FAILURES avisos). El estado se conserva; repite más tarde: $0"
fi
rm -f "$ENV_FILE"
log "Limpieza verificada: no quedan recursos del laboratorio 02C"
