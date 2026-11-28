#!/usr/bin/env bash
# Despliega el Laboratorio 02B: hub-spoke con Azure Firewall y Firewall Policy jerárquica.
# Es idempotente: si se interrumpe, vuelve a ejecutarlo.
# shellcheck source=00-common.sh
source "$(dirname "${BASH_SOURCE[0]}")/00-common.sh"

require_login
require_extension azure-firewall
# Lo que exportes en esta ejecución tiene prioridad sobre el estado guardado
REQ_LOCATION="${LOCATION:-}"
REQ_VM_SIZE="${VM_SIZE:-}"
load_config
recover_suffix "$RG"
if [[ -z "${SUFFIX:-}" ]]; then SUFFIX="$(new_suffix)"; fi
set_names

log "1. Comprobaciones previas (sufijo $SUFFIX)"
warn "Azure Firewall se factura por hora desde que se crea. Ejecuta la limpieza el mismo día."
for ns in Microsoft.Network Microsoft.Compute Microsoft.OperationalInsights Microsoft.Insights; do
  az provider register --namespace "$ns" --wait -o none
done

HAS_RG="no"
if rg_exists "$RG"; then
  HAS_RG="si"
  LOCATION="$(az group show --name "$RG" --query location -o tsv)"
  [[ -z "$REQ_LOCATION" || "$REQ_LOCATION" == "$LOCATION" ]] ||
    die "$RG ya existe en $LOCATION. Para cambiar de región ejecuta antes ./scripts/03-cleanup.sh"
else
  # Sin grupo no hay nada creado: el estado de un intento anterior no obliga
  LOCATION="${REQ_LOCATION:-eastus}"
  VM_SIZE=""
fi

missing=0
for vm in "$VM_WEB" "$VM_CLIENT"; do
  exists az vm show -g "$RG" -n "$vm" || missing=$((missing + 1))
done

if ((missing > 0)); then
  ALLOWED="$(allowed_regions)" || {
    warn "No se pudieron leer las políticas de región; se continúa sin ese filtro."
    ALLOWED=""
  }
  [[ -z "$ALLOWED" ]] || info "Regiones permitidas por tu suscripción: $(paste -sd' ' <<<"$ALLOWED")"
  REGIONS=("$LOCATION")
  if [[ "$HAS_RG" == "no" && -z "$REQ_LOCATION" && -n "$ALLOWED" ]]; then
    while read -r region; do
      [[ "$region" == "$LOCATION" ]] || REGIONS+=("$region")
    done <<<"$ALLOWED"
  fi
  if [[ -n "$REQ_VM_SIZE" ]]; then
    SIZES=("$REQ_VM_SIZE")
  elif [[ -n "$VM_SIZE" ]]; then
    SIZES=("$VM_SIZE" "${VM_CANDIDATES[@]}")
  else
    SIZES=("${VM_CANDIDATES[@]}")
  fi
  CHOSEN=""
  for region in "${REGIONS[@]}"; do
    if [[ -n "$ALLOWED" ]] && ! grep -qx "$region" <<<"$ALLOWED"; then
      info "$region: no está permitida por la política de tu suscripción"
      continue
    fi
    info "Buscando un tamaño de VM en $region"
    if CHOSEN="$(pick_vm_size "$region" "$missing" "${SIZES[@]}")"; then
      LOCATION="$region"
      break
    fi
  done
  [[ -n "$CHOSEN" ]] ||
    die "No hay una combinación válida de región y tamaño. Revisa los avisos anteriores y exporta LOCATION o VM_SIZE."
  VM_SIZE="$CHOSEN"
  info "Se usará $VM_SIZE en $LOCATION"
fi
# El estado se guarda solo cuando las comprobaciones pasaron
save_state

log "2. Grupo de recursos y Log Analytics"
ensure_rg "$RG" "$LOCATION"
exists az monitor log-analytics workspace show -g "$RG" -n "$LAW_NAME" ||
  az monitor log-analytics workspace create -g "$RG" -n "$LAW_NAME" -l "$LOCATION" -o none
LAW_ID="$(az monitor log-analytics workspace show -g "$RG" -n "$LAW_NAME" --query id -o tsv)"

log "3. Redes hub-spoke"
ensure_vnet() { # nombre prefijo
  exists az network vnet show -g "$RG" -n "$1" ||
    az network vnet create -g "$RG" -n "$1" -l "$LOCATION" --address-prefixes "$2" -o none
}
ensure_vnet vnet-hub "$HUB_PREFIX"
ensure_vnet vnet-spoke-client "$CLIENT_VNET_PREFIX"
ensure_vnet vnet-spoke-web "$WEB_VNET_PREFIX"
# Nombre de subred obligatorio para Azure Firewall; mínimo /26
exists az network vnet subnet show -g "$RG" --vnet-name vnet-hub -n AzureFirewallSubnet ||
  az network vnet subnet create -g "$RG" --vnet-name vnet-hub -n AzureFirewallSubnet \
    --address-prefixes "$FW_SUBNET_PREFIX" -o none

ensure_spoke_subnet() { # vnet subred prefijo nsg
  exists az network nsg show -g "$RG" -n "$4" ||
    az network nsg create -g "$RG" -n "$4" -l "$LOCATION" -o none
  exists az network vnet subnet show -g "$RG" --vnet-name "$1" -n "$2" ||
    az network vnet subnet create -g "$RG" --vnet-name "$1" -n "$2" --address-prefixes "$3" \
      --network-security-group "$4" --default-outbound-access false -o none
}
ensure_spoke_subnet vnet-spoke-client snet-client "$CLIENT_SUBNET_PREFIX" nsg-client
ensure_spoke_subnet vnet-spoke-web snet-web "$WEB_SUBNET_PREFIX" nsg-web

# Los spokes solo se conectan con el hub: el tráfico entre ellos pasa por el firewall
ensure_peering() { # nombre vnet-local vnet-remota
  local remote_id
  exists az network vnet peering show -g "$RG" --vnet-name "$2" -n "$1" && return 0
  remote_id="$(az network vnet show -g "$RG" -n "$3" --query id -o tsv)"
  az network vnet peering create -g "$RG" -n "$1" --vnet-name "$2" --remote-vnet "$remote_id" \
    --allow-vnet-access true --allow-forwarded-traffic true -o none
}
ensure_peering hub-to-client vnet-hub vnet-spoke-client
ensure_peering client-to-hub vnet-spoke-client vnet-hub
ensure_peering hub-to-web vnet-hub vnet-spoke-web
ensure_peering web-to-hub vnet-spoke-web vnet-hub

log "4. IP pública del firewall"
exists az network public-ip show -g "$RG" -n "$PIP_NAME" ||
  az network public-ip create -g "$RG" -n "$PIP_NAME" -l "$LOCATION" \
    --sku Standard --allocation-method Static -o none

# Las reglas se crean ANTES de asociar la política: así cada cambio es más rápido.
log "5. Política padre (línea base corporativa)"
exists az network firewall policy show -g "$RG" -n "$POL_PARENT" ||
  az network firewall policy create -g "$RG" -n "$POL_PARENT" -l "$LOCATION" \
    --sku Standard --threat-intel-mode Deny --enable-dns-proxy true -o none
SPOKES=("$CLIENT_VNET_PREFIX" "$WEB_VNET_PREFIX")

retry 6 20 ensure_rcg "$POL_PARENT" "$RCG_CORP_NET" 400
# Run Command necesita salida por 443 hacia IP públicas de Azure para devolver resultados
retry 6 20 ensure_filter_rule "$POL_PARENT" "$RCG_CORP_NET" "$COL_CORP_PLATFORM" 100 Allow \
  allow-azure-443 NetworkRule --ip-protocols TCP --source-addresses "${SPOKES[@]}" \
  --destination-addresses AzureCloud --destination-ports 443

retry 6 20 ensure_rcg "$POL_PARENT" "$RCG_CORP_APP" 500
retry 6 20 ensure_filter_rule "$POL_PARENT" "$RCG_CORP_APP" "$COL_CORP_DENY" 100 Deny \
  deny-wikipedia ApplicationRule --source-addresses "${SPOKES[@]}" \
  --protocols Http=80 Https=443 --target-fqdns "wikipedia.org" "*.wikipedia.org"

log "6. Política hija (entorno de producción), hereda de la padre"
PARENT_ID="$(policy_prop "$POL_PARENT" id)"
exists az network firewall policy show -g "$RG" -n "$POL_CHILD" ||
  az network firewall policy create -g "$RG" -n "$POL_CHILD" -l "$LOCATION" \
    --sku Standard --base-policy "$PARENT_ID" --threat-intel-mode Deny -o none

SOURCE_IP="$(my_source_ip)"
retry 6 20 ensure_rcg "$POL_CHILD" "$RCG_PROD_DNAT" 100
retry 6 20 ensure_dnat_rule "$SOURCE_IP"

retry 6 20 ensure_rcg "$POL_CHILD" "$RCG_PROD_NET" 150
retry 6 20 ensure_filter_rule "$POL_CHILD" "$RCG_PROD_NET" "$COL_PROD_NET" 100 Allow \
  client-to-web-http NetworkRule --ip-protocols TCP --source-addresses "$CLIENT_SUBNET_PREFIX" \
  --destination-addresses "$WEB_SUBNET_PREFIX" --destination-ports 80

retry 6 20 ensure_rcg "$POL_CHILD" "$RCG_PROD_APP" 200
retry 6 20 ensure_filter_rule "$POL_CHILD" "$RCG_PROD_APP" "$COL_PROD_APP" 100 Allow \
  allow-web ApplicationRule --source-addresses "$CLIENT_SUBNET_PREFIX" \
  --protocols Http=80 Https=443 --target-fqdns "$FQDN_ALLOWED" "$FQDN_PARENT_DENY"
retry 6 20 ensure_filter_rule "$POL_CHILD" "$RCG_PROD_APP" "$COL_PROD_APP" 100 Allow \
  allow-egress-ip-check ApplicationRule --source-addresses "$CLIENT_SUBNET_PREFIX" \
  --protocols Https=443 --target-fqdns "$FQDN_EGRESS_IP"
# Permitido a propósito: demuestra que Threat Intelligence bloquea antes que las reglas
retry 6 20 ensure_filter_rule "$POL_CHILD" "$RCG_PROD_APP" "$COL_PROD_APP" 100 Allow \
  allow-threat-intel-test ApplicationRule --source-addresses "$CLIENT_SUBNET_PREFIX" \
  --protocols Http=80 --target-fqdns "$FQDN_THREAT"

log "7. Azure Firewall Standard asociado a la política hija (tarda varios minutos)"
CHILD_ID="$(policy_prop "$POL_CHILD" id)"
exists az network firewall show -g "$RG" -n "$FW_NAME" ||
  az network firewall create -g "$RG" -n "$FW_NAME" -l "$LOCATION" \
    --sku AZFW_VNet --tier Standard --firewall-policy "$CHILD_ID" \
    --vnet-name vnet-hub --conf-name ipconfig-hub --public-ip "$PIP_NAME" -o none
if [[ "$(fw_prop "length(ipConfigurations || \`[]\`)")" == "0" ]]; then
  az network firewall ip-config create -g "$RG" -f "$FW_NAME" -n ipconfig-hub \
    --vnet-name vnet-hub --public-ip-address "$PIP_NAME" -o none
fi
ASSOCIATED="$(fw_prop firewallPolicy.id)"
if [[ "${ASSOCIATED##*/}" != "$POL_CHILD" ]]; then
  az network firewall update -g "$RG" -n "$FW_NAME" --firewall-policy "$CHILD_ID" -o none
fi
fw_ready() { [[ "$(fw_prop provisioningState)" == "Succeeded" ]]; }
wait_until "firewall en estado Succeeded" 40 30 fw_ready ||
  die "El firewall no llegó a Succeeded. Revisa: az network firewall show -g $RG -n $FW_NAME"
FW_IP="$(fw_private_ip)"
[[ -n "$FW_IP" && "$FW_IP" != "None" ]] || die "El firewall no tiene IP privada."

log "8. Diagnóstico: logs estructurados hacia Log Analytics"
FW_ID="$(fw_prop id)"
LOGS='[{"category":"AZFWApplicationRule","enabled":true},{"category":"AZFWNetworkRule","enabled":true},{"category":"AZFWNatRule","enabled":true},{"category":"AZFWThreatIntel","enabled":true},{"category":"AZFWDnsQuery","enabled":true}]'
az monitor diagnostic-settings create --name diag-afw-law --resource "$FW_ID" \
  --workspace "$LAW_ID" --export-to-resource-specific true --logs "$LOGS" -o none

log "9. Enrutamiento forzado y DNS proxy en los spokes"
exists az network route-table show -g "$RG" -n "$RT_NAME" ||
  az network route-table create -g "$RG" -n "$RT_NAME" -l "$LOCATION" \
    --disable-bgp-route-propagation true -o none
az network route-table route create -g "$RG" --route-table-name "$RT_NAME" -n default-via-afw \
  --address-prefix 0.0.0.0/0 --next-hop-type VirtualAppliance \
  --next-hop-ip-address "$FW_IP" -o none
az network vnet subnet update -g "$RG" --vnet-name vnet-spoke-client -n snet-client \
  --route-table "$RT_NAME" -o none
az network vnet subnet update -g "$RG" --vnet-name vnet-spoke-web -n snet-web \
  --route-table "$RT_NAME" -o none
for vnet in vnet-spoke-client vnet-spoke-web; do
  az network vnet update -g "$RG" -n "$vnet" --dns-servers "$FW_IP" -o none
done

log "10. Máquinas virtuales sin IP pública"
ensure_nic() { # nic vnet subred ip
  exists az network nic show -g "$RG" -n "$1" ||
    az network nic create -g "$RG" -n "$1" -l "$LOCATION" --vnet-name "$2" --subnet "$3" \
      --private-ip-address "$4" -o none
}
ensure_nic "$NIC_CLIENT" vnet-spoke-client snet-client "$CLIENT_IP"
ensure_nic "$NIC_WEB" vnet-spoke-web snet-web "$WEB_IP"

CLOUD_INIT="$(mktemp)"
trap 'rm -f "$CLOUD_INIT"' EXIT
sed "s/__MARKER__/$WEB_MARKER/" "$LAB_DIR/scripts/cloud-init-web.yaml" >"$CLOUD_INIT"

ensure_vm() { # vm nic [argumentos extra]
  local vm="$1" nic="$2"
  shift 2
  exists az vm show -g "$RG" -n "$vm" ||
    az vm create -g "$RG" -n "$vm" -l "$LOCATION" --nics "$nic" --image "$VM_IMAGE" \
      --size "$VM_SIZE" --admin-username "$VM_ADMIN" --generate-ssh-keys \
      --storage-sku Standard_LRS --os-disk-delete-option Delete "$@" -o none
}
ensure_vm "$VM_WEB" "$NIC_WEB" --custom-data "$CLOUD_INIT"
ensure_vm "$VM_CLIENT" "$NIC_CLIENT"

log "11. Comprobación del servidor web (a través de Run Command)"
WEB_OUTPUT=""
web_ready() {
  # Si la web no responde, la VM devuelve además el estado de cloud-init
  WEB_OUTPUT="$(run_in_vm "$VM_WEB" 'cloud-init status --wait >/dev/null 2>&1
curl -sS -m 10 http://127.0.0.1/ || cloud-init status --long')" || return 1
  grep -q "$WEB_MARKER" <<<"$WEB_OUTPUT"
}
if ! wait_until "servidor web listo" 6 30 web_ready; then
  printf 'Última respuesta de %s:\n%s\n' "$VM_WEB" "${WEB_OUTPUT:-(Run Command no devolvió salida)}" >&2
  die "El servidor web no respondió. Corrige la causa, elimina $VM_WEB y repite el despliegue."
fi

log "Despliegue completado"
info "Firewall: $FW_NAME (IP privada $FW_IP, IP pública $(fw_public_ip))"
info "Política asociada: $POL_CHILD, que hereda de $POL_PARENT"
info "Siguiente paso: ./scripts/02-test.sh all"
