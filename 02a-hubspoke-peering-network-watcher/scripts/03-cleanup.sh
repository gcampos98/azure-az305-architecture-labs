#!/usr/bin/env bash
# Elimina el Laboratorio 02A y verifica el resultado.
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
[[ -z "${SUFFIX:-}" ]] || set_names
if rg_exists "$RG"; then LOCATION="$(az group show --name "$RG" --query location -o tsv)"; fi

# El Connection Monitor vive en NetworkWatcherRG: borrar el grupo del lab no lo elimina
monitor_names() { # deja en QUERY los monitores de este lab en la región del hub
  local filter="starts_with(name, '$CM_PREFIX')" n
  [[ -z "${SUFFIX:-}" ]] || filter="name=='$CM_NAME'"
  QUERY=""
  n="$(az network watcher list --query "length([?location=='$LOCATION'])" -o tsv)" || {
    fail "No se pudo consultar Network Watcher."
    return 1
  }
  [[ "$n" != "0" ]] || return 0
  query az network watcher connection-monitor list -l "$LOCATION" --query "[?$filter].name" -o tsv
}

if [[ "$MODE" != "--verify" ]]; then
  confirm_delete "$MODE" "$RG" "Connection Monitor del lab en $LOCATION"
  log "1. Connection Monitor"
  if monitor_names; then
    while read -r name; do
      [[ -n "$name" ]] || continue
      az network watcher connection-monitor delete -l "$LOCATION" -n "$name" -o none ||
        fail "No se pudo eliminar $name."
    done <<<"$QUERY"
  fi
  if own_rg "$RG"; then
    if [[ -n "${SUFFIX:-}" ]]; then
      log "2. Log Analytics (borrado definitivo, sin soft delete)"
      if query az monitor log-analytics workspace list -g "$RG" \
        --query "length([?name=='$LAW_NAME'])" -o tsv && [[ "$QUERY" != "0" ]]; then
        az monitor log-analytics workspace delete -g "$RG" -n "$LAW_NAME" --force true --yes -o none ||
          fail "No se pudo eliminar $LAW_NAME."
      fi
    fi
    log "3. Grupo de recursos"
    az group delete -n "$RG" --yes --no-wait || fail "No se pudo solicitar el borrado de $RG."
  fi
fi

log "4. Verificación"
group_gone() { pending_groups "$RG"; ((${#PENDING[@]} == 0)); }
if [[ "$MODE" == "--verify" ]]; then
  pending_groups "$RG"
else
  wait_until "borrado de $RG" "$DEL_POLLS" "$DEL_WAIT" group_gone || true
fi
for rg in "${PENDING[@]}"; do fail "El grupo $rg todavía existe: puede seguir generando costo."; done
if monitor_names && [[ -n "$QUERY" ]]; then
  fail "Quedan Connection Monitor del lab en $LOCATION: $QUERY"
fi

if ((FAILURES > 0)); then
  die "Limpieza INCOMPLETA ($FAILURES avisos). El estado se conserva; repite más tarde: $0"
fi
rm -f "$ENV_FILE"
log "Limpieza verificada: no quedan recursos del laboratorio 02A ($NW_RG se conserva)"
