#!/usr/bin/env bash
# Despliega el Laboratorio 02A: hub-spoke entre dos regiones y Network Watcher.
# Es idempotente: si se interrumpe, vuelve a ejecutarlo.
# shellcheck source=00-common.sh
source "$(dirname "${BASH_SOURCE[0]}")/00-common.sh"

require_login
# Lo que exportes en esta ejecución tiene prioridad sobre el estado guardado
REQ_LOCATION="${LOCATION:-}"
REQ_SPOKE="${LOCATION_SPOKE:-}"
REQ_VM_SIZE="${VM_SIZE:-}"
load_config
recover_suffix "$RG"
if [[ -z "${SUFFIX:-}" ]]; then SUFFIX="$(new_suffix)"; fi
set_names

log "1. Comprobaciones previas (sufijo $SUFFIX)"
warn "NAT Gateway, IP públicas, VM y logs generan costo. Ejecuta la limpieza el mismo día."
for ns in Microsoft.Network Microsoft.Compute Microsoft.OperationalInsights Microsoft.Insights; do
  az provider register --namespace "$ns" --wait -o none
done

# Una región queda fijada cuando ya existen recursos en ella
HUB_FIXED="no" SPOKE_FIXED="no"
if rg_exists "$RG"; then
  LOCATION="$(az group show --name "$RG" --query location -o tsv)"
  HUB_FIXED="si"
  [[ -z "$REQ_LOCATION" || "$REQ_LOCATION" == "$LOCATION" ]] ||
    die "$RG ya existe en $LOCATION. Para cambiar de región ejecuta antes ./scripts/03-cleanup.sh"
  if exists az network vnet show -g "$RG" -n "$VNET_SPOKE"; then
    LOCATION_SPOKE="$(az network vnet show -g "$RG" -n "$VNET_SPOKE" --query location -o tsv)"
    SPOKE_FIXED="si"
    [[ -z "$REQ_SPOKE" || "$REQ_SPOKE" == "$LOCATION_SPOKE" ]] ||
      die "El spoke ya existe en $LOCATION_SPOKE. Limpia antes de cambiar de región."
  fi
else
  # Sin grupo no hay nada creado: el estado de un intento anterior no obliga
  LOCATION="${REQ_LOCATION:-eastus}"
  LOCATION_SPOKE="${REQ_SPOKE:-westus2}"
  VM_SIZE_HUB="" VM_SIZE_SPOKE=""
fi
[[ -n "$REQ_SPOKE" && "$SPOKE_FIXED" == "no" ]] && LOCATION_SPOKE="$REQ_SPOKE"

ALLOWED="$(allowed_regions)" || {
  warn "No se pudieron leer las políticas de región; se continúa sin ese filtro."
  ALLOWED=""
}
[[ -z "$ALLOWED" ]] || info "Regiones permitidas por tu suscripción: $(paste -sd' ' <<<"$ALLOWED")"

# place_vm <región preferida> <fija si|no> <región excluida> <tamaños...>
# Imprime "región tamaño" para una VM.
place_vm() {
  local preferred="$1" fixed="$2" exclude="$3" region size
  local regions=("$preferred") others
  shift 3
  if [[ "$fixed" == "no" ]]; then
    others="$ALLOWED"
    [[ -n "$others" ]] || others="$(printf '%s\n' "${FALLBACK_REGIONS[@]}")"
    while read -r region; do
      [[ -z "$region" || "$region" == "$preferred" ]] || regions+=("$region")
    done <<<"$others"
  fi
  for region in "${regions[@]}"; do
    [[ "$region" != "$exclude" ]] || continue
    if [[ -n "$ALLOWED" ]] && ! grep -qx "$region" <<<"$ALLOWED"; then
      info "$region: no está permitida por la política de tu suscripción" >&2
      continue
    fi
    info "Buscando un tamaño de VM en $region" >&2
    if size="$(pick_vm_size "$region" 1 "$@")"; then
      printf '%s %s' "$region" "$size"
      return 0
    fi
  done
  return 1
}

# sizes_for <tamaño guardado>: llena SIZES según lo pedido
sizes_for() {
  if [[ -n "$REQ_VM_SIZE" ]]; then
    SIZES=("$REQ_VM_SIZE")
  elif [[ -n "$1" ]]; then
    SIZES=("$1" "${VM_CANDIDATES[@]}")
  else
    SIZES=("${VM_CANDIDATES[@]}")
  fi
}

# Una región sin VM todavía puede cambiar si no hay recursos creados en ella
if ! exists az vm show -g "$RG" -n "$VM_HUB"; then
  sizes_for "$VM_SIZE_HUB"
  # Si pediste una región concreta, no se prueban otras
  fixed="$HUB_FIXED"
  [[ -z "$REQ_LOCATION" ]] || fixed="si"
  exclude=""
  [[ "$SPOKE_FIXED" == "no" ]] || exclude="$LOCATION_SPOKE"
  placement="$(place_vm "$LOCATION" "$fixed" "$exclude" "${SIZES[@]}")" ||
    die "No hay región y tamaño válidos para el hub. Revisa los avisos y exporta LOCATION o VM_SIZE."
  read -r LOCATION VM_SIZE_HUB <<<"$placement"
fi
if ! exists az vm show -g "$RG" -n "$VM_SPOKE"; then
  sizes_for "$VM_SIZE_SPOKE"
  fixed="$SPOKE_FIXED"
  [[ -z "$REQ_SPOKE" ]] || fixed="si"
  placement="$(place_vm "$LOCATION_SPOKE" "$fixed" "$LOCATION" "${SIZES[@]}")" ||
    die "No hay región y tamaño válidos para el spoke. Revisa los avisos y exporta LOCATION_SPOKE o VM_SIZE."
  read -r LOCATION_SPOKE VM_SIZE_SPOKE <<<"$placement"
fi
[[ "$LOCATION" != "$LOCATION_SPOKE" ]] || die "El hub y el spoke deben estar en regiones distintas."
info "Hub: $LOCATION (${VM_SIZE_HUB:-existente}) | Spoke: $LOCATION_SPOKE (${VM_SIZE_SPOKE:-existente})"
# El estado se guarda solo cuando las comprobaciones pasaron
save_state

log "2. Grupo de recursos, Log Analytics y Network Watcher"
ensure_rg "$RG" "$LOCATION"
exists az monitor log-analytics workspace show -g "$RG" -n "$LAW_NAME" ||
  az monitor log-analytics workspace create -g "$RG" -n "$LAW_NAME" -l "$LOCATION" -o none
LAW_ID="$(az monitor log-analytics workspace show -g "$RG" -n "$LAW_NAME" --query id -o tsv)"
ensure_watcher() { # región
  local n
  n="$(az network watcher list --query "length([?location=='$1'])" -o tsv)"
  [[ "$n" == "0" ]] || return 0
  info "Habilitando Network Watcher en $1"
  rg_exists "$NW_RG" || az group create --name "$NW_RG" --location "$1" -o none
  az network watcher configure -g "$NW_RG" -l "$1" --enabled true -o none
}
ensure_watcher "$LOCATION"
ensure_watcher "$LOCATION_SPOKE"

log "3. NSG, redes y subredes privadas"
ensure_network() { # vnet prefijo subred prefijo-subred nsg región
  exists az network nsg show -g "$RG" -n "$5" ||
    az network nsg create -g "$RG" -n "$5" -l "$6" -o none
  exists az network vnet show -g "$RG" -n "$1" ||
    az network vnet create -g "$RG" -n "$1" -l "$6" --address-prefixes "$2" -o none
  exists az network vnet subnet show -g "$RG" --vnet-name "$1" -n "$3" ||
    az network vnet subnet create -g "$RG" --vnet-name "$1" -n "$3" --address-prefixes "$4" \
      --network-security-group "$5" --default-outbound-access false -o none
}
ensure_network "$VNET_HUB" "$HUB_PREFIX" "$SUBNET_HUB" "$HUB_SUBNET_PREFIX" "$NSG_HUB" "$LOCATION"
ensure_network "$VNET_SPOKE" "$SPOKE_PREFIX" "$SUBNET_SPOKE" "$SPOKE_SUBNET_PREFIX" \
  "$NSG_SPOKE" "$LOCATION_SPOKE"

log "4. Global VNet Peering (en ambos sentidos)"
ensure_peering() { # nombre vnet-local vnet-remota
  local remote_id
  exists az network vnet peering show -g "$RG" --vnet-name "$2" -n "$1" && return 0
  remote_id="$(vnet_id "$3")"
  az network vnet peering create -g "$RG" -n "$1" --vnet-name "$2" --remote-vnet "$remote_id" \
    --allow-vnet-access true -o none
}
ensure_peering hub-to-spoke "$VNET_HUB" "$VNET_SPOKE"
ensure_peering spoke-to-hub "$VNET_SPOKE" "$VNET_HUB"

log "5. Salida explícita a Internet (NAT Gateway por región)"
ensure_nat() { # nombre región vnet subred
  exists az network public-ip show -g "$RG" -n "pip-$1" ||
    az network public-ip create -g "$RG" -n "pip-$1" -l "$2" --sku Standard \
      --allocation-method Static -o none
  exists az network nat gateway show -g "$RG" -n "$1" ||
    az network nat gateway create -g "$RG" -n "$1" -l "$2" --public-ip-addresses "pip-$1" -o none
  az network vnet subnet update -g "$RG" --vnet-name "$3" -n "$4" --nat-gateway "$1" -o none
}
ensure_nat natgw-hub "$LOCATION" "$VNET_HUB" "$SUBNET_HUB"
ensure_nat natgw-spoke "$LOCATION_SPOKE" "$VNET_SPOKE" "$SUBNET_SPOKE"

log "6. Tabla de rutas del hub (vacía; la prueba de UDR agrega una ruta)"
exists az network route-table show -g "$RG" -n "$RT_HUB" ||
  az network route-table create -g "$RG" -n "$RT_HUB" -l "$LOCATION" -o none
az network vnet subnet update -g "$RG" --vnet-name "$VNET_HUB" -n "$SUBNET_HUB" \
  --route-table "$RT_HUB" -o none

log "7. Máquinas virtuales sin IP pública"
ensure_nic() { # nic vnet subred ip región
  exists az network nic show -g "$RG" -n "$1" ||
    az network nic create -g "$RG" -n "$1" -l "$5" --vnet-name "$2" --subnet "$3" \
      --private-ip-address "$4" -o none
}
ensure_nic "$NIC_HUB" "$VNET_HUB" "$SUBNET_HUB" "$HUB_IP" "$LOCATION"
ensure_nic "$NIC_SPOKE" "$VNET_SPOKE" "$SUBNET_SPOKE" "$SPOKE_IP" "$LOCATION_SPOKE"

CLOUD_INIT="$(mktemp)"
trap 'rm -f "$CLOUD_INIT"' EXIT
sed "s/__MARKER__/$WEB_MARKER/" "$LAB_DIR/scripts/cloud-init-web.yaml" >"$CLOUD_INIT"

ensure_vm() { # vm nic región variable-del-tamaño [argumentos extra]
  local vm="$1" nic="$2" region="$3" size_var="$4"
  shift 4
  if exists az vm show -g "$RG" -n "$vm"; then return 0; fi
  sizes_for "${!size_var}"
  create_vm "$vm" "$region" "${!size_var}" "${SIZES[*]}" --nics "$nic" --image "$VM_IMAGE" \
    --admin-username "$VM_ADMIN" --generate-ssh-keys \
    --storage-sku Standard_LRS --os-disk-delete-option Delete "$@" ||
    die "No se pudo crear $vm en $region. Si el error es de capacidad, ejecuta ./scripts/03-cleanup.sh y despliega con otra región (LOCATION o LOCATION_SPOKE)."
  printf -v "$size_var" '%s' "$VM_SIZE_USED"
  save_state
}
ensure_vm "$VM_SPOKE" "$NIC_SPOKE" "$LOCATION_SPOKE" VM_SIZE_SPOKE --custom-data "$CLOUD_INIT"
ensure_vm "$VM_HUB" "$NIC_HUB" "$LOCATION" VM_SIZE_HUB

log "8. Comprobación del servidor web (a través de Run Command)"
WEB_OUTPUT=""
web_ready() {
  # Si la web no responde, la VM devuelve además el estado de cloud-init
  WEB_OUTPUT="$(run_in_vm "$VM_SPOKE" 'cloud-init status --wait >/dev/null 2>&1
curl -sS -m 10 http://127.0.0.1/ || cloud-init status --long')" || return 1
  grep -q "$WEB_MARKER" <<<"$WEB_OUTPUT"
}
if ! wait_until "servidor web listo" 6 30 web_ready; then
  printf 'Última respuesta de %s:\n%s\n' "$VM_SPOKE" "${WEB_OUTPUT:-(Run Command no devolvió salida)}" >&2
  die "El servidor web no respondió. Corrige la causa, elimina $VM_SPOKE y repite el despliegue."
fi

log "9. Agente de Network Watcher en el origen de las pruebas"
exists az vm extension show -g "$RG" --vm-name "$VM_HUB" -n AzureNetworkWatcherExtension ||
  az vm extension set -g "$RG" --vm-name "$VM_HUB" --publisher Microsoft.Azure.NetworkWatcher \
    --name NetworkWatcherAgentLinux --extension-instance-name AzureNetworkWatcherExtension \
    --version 1.4 -o none

log "10. Connection Monitor: $VM_HUB -> $VM_SPOKE por TCP 80"
create_monitor() {
  az network watcher connection-monitor create -n "$CM_NAME" -l "$LOCATION" \
    --endpoint-source-name "$VM_HUB" --endpoint-source-type AzureVM \
    --endpoint-source-resource-id "$(vm_id "$VM_HUB")" \
    --endpoint-dest-name "$VM_SPOKE" --endpoint-dest-type AzureVM \
    --endpoint-dest-resource-id "$(vm_id "$VM_SPOKE")" \
    --test-config-name tcp80 --protocol Tcp --tcp-port 80 --frequency 30 \
    --output-type Workspace --workspace-ids "$LAW_ID" --tags "lab=$LAB_TAG" -o none
}
exists az network watcher connection-monitor show -l "$LOCATION" -n "$CM_NAME" ||
  retry 5 30 create_monitor

log "Despliegue completado"
info "Hub: $VM_HUB en $LOCATION (${VM_SIZE_HUB:-existente}) | Spoke: $VM_SPOKE en $LOCATION_SPOKE (${VM_SIZE_SPOKE:-existente})"
info "Connection Monitor: $CM_NAME"
info "Siguiente paso: ./scripts/02-test.sh all"
