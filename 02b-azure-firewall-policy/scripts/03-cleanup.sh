#!/usr/bin/env bash
# Elimina el Laboratorio 02B y verifica el resultado.
# Uso: ./scripts/03-cleanup.sh [--yes | --verify]
# shellcheck source=00-common.sh
source "$(dirname "${BASH_SOURCE[0]}")/00-common.sh"

: "${DEL_POLLS:=60}"
: "${DEL_WAIT:=30}"

MODE="${1:-}"
case "$MODE" in ""|--yes|--verify) ;; *) die "Uso: $0 [--yes | --verify]" ;; esac

require_login
load_config
recover_suffix "$RG"
[[ -z "${SUFFIX:-}" ]] || set_names

if [[ "$MODE" != "--verify" ]]; then
  confirm_delete "$MODE" "$RG"
  if own_rg "$RG"; then
    if [[ -n "${SUFFIX:-}" ]]; then
      log "1. Log Analytics (borrado definitivo, sin soft delete)"
      if query az monitor log-analytics workspace list -g "$RG" \
        --query "length([?name=='$LAW_NAME'])" -o tsv && [[ "$QUERY" != "0" ]]; then
        az monitor log-analytics workspace delete -g "$RG" -n "$LAW_NAME" --force true --yes -o none ||
          fail "No se pudo eliminar $LAW_NAME."
      fi
    fi
    log "2. Grupo de recursos (el firewall tarda varios minutos en eliminarse)"
    az group delete -n "$RG" --yes --no-wait || fail "No se pudo solicitar el borrado de $RG."
  fi
fi

log "3. Verificación"
group_gone() { pending_groups "$RG"; ((${#PENDING[@]} == 0)); }
if [[ "$MODE" == "--verify" ]]; then
  pending_groups "$RG"
else
  wait_until "borrado de $RG" "$DEL_POLLS" "$DEL_WAIT" group_gone || true
fi
for rg in "${PENDING[@]}"; do fail "El grupo $rg todavía existe: el firewall puede seguir generando costo."; done

if ((FAILURES > 0)); then
  die "Limpieza INCOMPLETA ($FAILURES avisos). El estado se conserva; repite más tarde: $0 --verify"
fi
rm -f "$ENV_FILE"
log "Limpieza verificada: no quedan recursos del laboratorio 02B"
