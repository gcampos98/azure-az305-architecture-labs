#!/usr/bin/env bash
# Pruebas del Laboratorio 02A. Uso: ./scripts/02-test.sh <subcomando>
# shellcheck source=00-common.sh
source "$(dirname "${BASH_SOURCE[0]}")/00-common.sh"
# shellcheck source=../../shared/testing.sh
source "$LAB_DIR/../shared/testing.sh"

: "${PROBE_TRIES:=8}"
: "${PROBE_WAIT:=15}"
: "${HOP_TRIES:=12}"
: "${HOP_WAIT:=30}"
: "${LOG_POLLS:=18}"
: "${LOG_WAIT:=60}"
: "${LOG_MARGIN:=60}"

usage() {
  cat <<'MSG'
Uso: ./scripts/02-test.sh <subcomando>
  peering   Global VNet Peering, rutas efectivas, latencia y conectividad privada
  nsg       Bloqueo por NSG y diagnóstico con IP Flow Verify
  udr       Bloqueo por una ruta (UDR) y diagnóstico con Next Hop
  monitor   Connection Monitor: correcto, fallo provocado y recuperación
  all       Todas las anteriores, en ese orden
MSG
}

# --- Sondas --------------------------------------------------------------------
# probe_spoke: desde el hub prueba TCP 80 y 22 hacia la VM del spoke
probe_spoke() {
  run_in_vm "$VM_HUB" "if curl -4 -sS -m 10 http://$SPOKE_IP/ 2>/dev/null | grep -q '$WEB_MARKER'; then echo 'HTTP80|PERMITIDO'; else echo 'HTTP80|BLOQUEADO'; fi
if timeout 8 bash -c 'exec 3<>/dev/tcp/$SPOKE_IP/22' 2>/dev/null; then echo 'SSH22|PERMITIDO'; else echo 'SSH22|BLOQUEADO'; fi"
}

probe_value() { sed -n "s/^$2|//p" <<<"$1" | tail -n 1; }

# wait_probe <esperado 80> <esperado 22>: deja el último resultado en PROBE_80 y PROBE_22
wait_probe() {
  local out i
  for ((i = 1; i <= PROBE_TRIES; i++)); do
    out="$(probe_spoke)"
    PROBE_80="$(probe_value "$out" HTTP80)"
    PROBE_22="$(probe_value "$out" SSH22)"
    [[ -n "$PROBE_80" && -n "$PROBE_22" ]] || die "La VM no devolvió el resultado de la sonda: $out"
    [[ "$PROBE_80" != "$1" || "$PROBE_22" != "$2" ]] || return 0
    info "Aún HTTP=$PROBE_80 y SSH=$PROBE_22 ($i/$PROBE_TRIES)"
    sleep "$PROBE_WAIT"
  done
}

check_probe() { # momento esperado80 esperado22
  wait_probe "$2" "$3"
  check "$1: HTTP 80 desde el hub" "$2" "$PROBE_80"
  check "$1: SSH 22 desde el hub" "$3" "$PROBE_22"
}

# --- Network Watcher -----------------------------------------------------------
# IP Flow Verify en el sentido hub -> web, evaluado en la VM de destino
flow_inbound() {
  az network watcher test-ip-flow -g "$RG" --vm "$VM_SPOKE" --direction Inbound --protocol TCP \
    --local "$SPOKE_IP:80" --remote "$HUB_IP:50000" --query "join('|', [access, ruleName])" -o tsv
}

# El mismo flujo evaluado en la VM de origen
flow_outbound() {
  az network watcher test-ip-flow -g "$RG" --vm "$VM_HUB" --direction Outbound --protocol TCP \
    --local "$HUB_IP:50000" --remote "$SPOKE_IP:80" --query "join('|', [access, ruleName])" -o tsv
}

# check_flow <descripción> <función> <acceso esperado> <fragmento del nombre de regla>
check_flow() {
  local result="" access="" rule="" i
  for ((i = 1; i <= PROBE_TRIES; i++)); do
    result="$("$2")"
    access="${result%%|*}"
    rule="${result#*|}"
    [[ "$access" != "$3" || "${rule,,}" != *"${4,,}"* ]] || break
    info "Aún $access ($rule) ($i/$PROBE_TRIES)"
    sleep "$PROBE_WAIT"
  done
  check "$1: acceso" "$3" "$access"
  local found="$rule"
  [[ "${rule,,}" != *"${4,,}"* ]] || found="$4"
  check "$1: regla que decide" "$4" "$found"
}

# next_hop: deja el resultado en HOP_TYPE y HOP_TABLE
next_hop() {
  local out
  out="$(az network watcher show-next-hop -g "$RG" --vm "$VM_HUB" --source-ip "$HUB_IP" \
    --dest-ip "$SPOKE_IP" --query "[[nextHopType, routeTableId]]" -o tsv)"
  HOP_TYPE="" HOP_TABLE=""
  read -r HOP_TYPE HOP_TABLE <<<"$out" || true
}

# Clasifica el siguiente salto sin depender del nombre exacto del tipo de peering
hop_state() {
  case "$HOP_TYPE" in
    "" | None) echo "descartado" ;;
    Internet | VirtualAppliance | VirtualNetworkGateway) echo "$HOP_TYPE" ;;
    *) echo "red privada de Azure" ;;
  esac
}

# wait_next_hop <estado esperado>: repite la consulta, porque la primera respuesta
# después de cambiar una ruta puede no reflejar todavía el cambio
wait_next_hop() {
  local i
  for ((i = 1; i <= HOP_TRIES; i++)); do
    next_hop
    [[ "$(hop_state)" != "$1" ]] || return 0
    info "Next Hop aún informa: ${HOP_TYPE:-sin tipo}, ${HOP_TABLE##*/} ($i/$HOP_TRIES)"
    sleep "$HOP_WAIT"
  done
}

route_to() { # nic prefijo
  az network nic show-effective-route-table -g "$RG" -n "$1" \
    --query "value[?state=='Active' && addressPrefix[0]=='$2'] | [0].nextHopType" -o tsv
}

peering_kind() {
  if [[ "$1" == *Peering* ]]; then echo "peering"; else echo "${1:-sin ruta}"; fi
}

# --- 1. Peering ----------------------------------------------------------------
test_peering() {
  start_test "Global VNet Peering y conectividad privada"
  local pair vnet name hub_region spoke_region vm subnet route_hub route_spoke listen rtt
  hub_region="$(az network vnet show -g "$RG" -n "$VNET_HUB" --query location -o tsv)"
  spoke_region="$(az network vnet show -g "$RG" -n "$VNET_SPOKE" --query location -o tsv)"
  check "Las VNets están en regiones distintas" "si" \
    "$([[ "$hub_region" != "$spoke_region" ]] && echo si || echo no)"
  note "Regiones: hub $hub_region, spoke $spoke_region"
  for pair in "$VNET_HUB hub-to-spoke" "$VNET_SPOKE spoke-to-hub"; do
    read -r vnet name <<<"$pair"
    check "Peering $name" "Connected" \
      "$(az network vnet peering show -g "$RG" --vnet-name "$vnet" -n "$name" \
        --query peeringState -o tsv)"
  done
  for vm in "$VM_HUB" "$VM_SPOKE"; do
    check "IP públicas en $vm" "0" \
      "$(az vm list-ip-addresses -g "$RG" -n "$vm" \
        --query "length([0].virtualMachine.network.publicIpAddresses || \`[]\`)" -o tsv)"
  done
  for pair in "$VNET_HUB $SUBNET_HUB" "$VNET_SPOKE $SUBNET_SPOKE"; do
    read -r vnet subnet <<<"$pair"
    check "Valor de defaultOutboundAccess en $subnet (false = subred privada)" "false" \
      "$(az network vnet subnet show -g "$RG" --vnet-name "$vnet" -n "$subnet" \
        --query defaultOutboundAccess -o tsv | tr '[:upper:]' '[:lower:]')"
  done
  route_hub="$(route_to "$NIC_HUB" "$SPOKE_PREFIX")"
  route_spoke="$(route_to "$NIC_SPOKE" "$HUB_PREFIX")"
  check "Ruta efectiva del hub hacia el spoke" "peering" "$(peering_kind "$route_hub")"
  check "Ruta efectiva del spoke hacia el hub" "peering" "$(peering_kind "$route_spoke")"
  note "Tipo de ruta efectiva: ${route_hub:-sin ruta}"
  listen="$(run_in_vm "$VM_SPOKE" 'for p in 22 80; do
  if ss -ltnH | awk "{print \$4}" | grep -q ":$p\$"; then echo "LISTEN|$p|si"; else echo "LISTEN|$p|no"; fi
done')"
  check "Control: SSH (22) escuchando en $VM_SPOKE" "si" "$(probe_value "$listen" 'LISTEN|22')"
  check "Control: HTTP (80) escuchando en $VM_SPOKE" "si" "$(probe_value "$listen" 'LISTEN|80')"
  check_probe "Sin bloqueos" PERMITIDO PERMITIDO
  rtt="$(run_in_vm "$VM_HUB" "ping -c 10 -q $SPOKE_IP | sed -n 's/^rtt .* = /RTT|/p'")"
  rtt="$(probe_value "$rtt" RTT)"
  check "Respuesta a ping entre regiones" "si" "$([[ -n "$rtt" ]] && echo si || echo no)"
  note "Latencia hub -> spoke (min/media/max/desv): ${rtt:-sin datos}"
  finish_test 01-peering.txt
}

# --- 2. NSG --------------------------------------------------------------------
test_nsg() {
  start_test "Bloqueo por NSG diagnosticado con IP Flow Verify"
  local effective
  remove_nsg_block
  trap 'remove_nsg_block || warn "Quedó la regla temporal: repite la prueba nsg."' EXIT
  check_probe "Antes del bloqueo" PERMITIDO PERMITIDO
  check_flow "Antes, entrada en $VM_SPOKE" flow_inbound Allow AllowVnetInBound

  info "Agregando la regla $NSG_RULE en $NSG_SPOKE"
  add_nsg_block
  check_probe "Con la regla" BLOQUEADO PERMITIDO
  check_flow "Con la regla, entrada en $VM_SPOKE" flow_inbound Deny "$NSG_RULE"
  check_flow "Con la regla, salida de $VM_HUB" flow_outbound Allow AllowVnetOutBound
  next_hop
  check "Con la regla, Next Hop no cambia" "red privada de Azure" "$(hop_state)"
  effective="$(az network nic list-effective-nsg -g "$RG" -n "$NIC_SPOKE" \
    --query "length(value[].effectiveSecurityRules[] | [?contains(name, '$NSG_RULE')])" -o tsv)"
  check "La regla aparece entre las reglas efectivas de $NIC_SPOKE" "si" \
    "$([[ "$effective" =~ ^[1-9] ]] && echo si || echo no)"

  info "Retirando la regla"
  remove_nsg_block
  trap - EXIT
  check_probe "Regla retirada" PERMITIDO PERMITIDO
  check_flow "Regla retirada, entrada en $VM_SPOKE" flow_inbound Allow AllowVnetInBound
  finish_test 02-nsg.txt
}

# --- 3. UDR --------------------------------------------------------------------
test_udr() {
  start_test "Bloqueo por una ruta (UDR) diagnosticado con Next Hop"
  local route
  remove_udr_block
  trap 'remove_udr_block || warn "Quedó la ruta temporal: repite la prueba udr."' EXIT
  next_hop
  check "Antes, siguiente salto" "red privada de Azure" "$(hop_state)"
  check "Antes, origen de la ruta" "System Route" "$HOP_TABLE"
  note "Tipo de siguiente salto informado: $HOP_TYPE"

  info "Agregando la ruta $UDR_ROUTE en $RT_HUB"
  add_udr_block
  check_probe "Con la ruta" BLOQUEADO BLOQUEADO
  wait_next_hop "descartado"
  check "Con la ruta, siguiente salto" "descartado" "$(hop_state)"
  check "Con la ruta, tabla responsable" "$RT_HUB" "${HOP_TABLE##*/}"
  # Sin coincidencias la consulta devuelve vacío en lugar de fallar
  route="$(az network nic show-effective-route-table -g "$RG" -n "$NIC_HUB" \
    --query "value[?state=='Active' && addressPrefix[0]=='$SPOKE_IP/32'].[nextHopType, source]" \
    -o tsv)"
  check "Con la ruta, ruta efectiva más específica" "None User" "${route//$'\t'/ }"
  check_flow "Con la ruta, IP Flow Verify (no evalúa rutas)" flow_outbound Allow AllowVnetOutBound

  info "Retirando la ruta"
  remove_udr_block
  trap - EXIT
  check_probe "Ruta retirada" PERMITIDO PERMITIDO
  wait_next_hop "red privada de Azure"
  check "Ruta retirada, siguiente salto" "red privada de Azure" "$(hop_state)"
  finish_test 03-udr.txt
}

# --- 4. Connection Monitor -----------------------------------------------------
WORKSPACE_ID=""

law_query() { # KQL [argumentos de salida]
  local kql="$1"
  shift
  az monitor log-analytics query -w "$WORKSPACE_ID" --analytics-query "$kql" "$@"
}

# monitor_rows <desde UTC> <condición KQL>: número de resultados (0 si aún no hay tabla)
monitor_rows() {
  local n
  n="$(law_query "NWConnectionMonitorTestResult
| where ConnectionMonitorResourceId contains '$CM_NAME' and TimeGenerated > datetime($1)
| where ChecksTotal > 0 and $2
| count" --query "[0].Count" -o tsv 2>/dev/null)" || n=0
  echo "${n:-0}"
}

has_rows() { [[ "$(monitor_rows "$1" "$2")" != "0" ]]; }

utc_in() { date -u -d "+$1 seconds" +%Y-%m-%dT%H:%M:%SZ; }

# check_monitor <descripción> <desde> <condición>
check_monitor() {
  local found="sin resultados"
  if wait_until "$1 en Log Analytics" "$LOG_POLLS" "$LOG_WAIT" has_rows "$2" "$3"; then
    found="registrado"
  fi
  check "$1" "registrado" "$found"
}

test_monitor() {
  start_test "Connection Monitor: correcto, fallo y recuperación"
  info "La ingesta de resultados tarda varios minutos. Mantén activa la sesión de Cloud Shell."
  require_extension log-analytics
  local since
  WORKSPACE_ID="$(az monitor log-analytics workspace show -g "$RG" -n "$LAW_NAME" \
    --query customerId -o tsv)"
  remove_nsg_block
  remove_udr_block
  trap 'remove_nsg_block || warn "Quedó la regla temporal: repite la prueba nsg."' EXIT

  since="$(utc_in 0)"
  check_monitor "Pruebas correctas antes del fallo" "$since" "ChecksFailed == 0"

  info "Provocando el fallo con $NSG_RULE"
  add_nsg_block
  since="$(utc_in "$LOG_MARGIN")"
  check_monitor "Pruebas fallidas con la regla de bloqueo" "$since" "ChecksFailed == ChecksTotal"

  info "Retirando la regla"
  remove_nsg_block
  trap - EXIT
  since="$(utc_in "$LOG_MARGIN")"
  check_monitor "Pruebas correctas después de retirarla" "$since" "ChecksFailed == 0"

  note ""
  note "Consulta: queries/connection-monitor.kql"
  note "$(law_query "$(cat "$LAB_DIR/queries/connection-monitor.kql")" -o table)"
  finish_test 04-connection-monitor.txt
}

# require_extension: instala la extensión de Azure CLI si falta
require_extension() {
  az extension show --name "$1" -o none 2>/dev/null ||
    az extension add --name "$1" --only-show-errors -o none
}

run_test() {
  case "$1" in
    peering) test_peering ;;
    nsg) test_nsg ;;
    udr) test_udr ;;
    monitor) test_monitor ;;
  esac
}

ALL_TESTS=(peering nsg udr monitor)

CMD="${1:-}"
case "$CMD" in
  peering | nsg | udr | monitor | all) ;;
  *) usage; exit 1 ;;
esac

require_login
require_deployment

if [[ "$CMD" == "all" ]]; then
  for t in "${ALL_TESTS[@]}"; do run_test "$t"; done
else
  run_test "$CMD"
fi
