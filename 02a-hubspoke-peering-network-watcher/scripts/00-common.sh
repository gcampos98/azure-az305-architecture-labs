#!/usr/bin/env bash
# Configuración y funciones del Laboratorio 02A. No se ejecuta directamente.
# Las variables definidas aquí las usan los scripts que cargan este archivo.
# shellcheck disable=SC2034
set -Eeuo pipefail

LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LAB_TAG="az305-lab02a"
STATE_VARS=(SUFFIX RG_PREFIX LOCATION LOCATION_SPOKE VM_SIZE_HUB VM_SIZE_SPOKE VM_IMAGE)
# shellcheck source=../../shared/common.sh
source "$LAB_DIR/../shared/common.sh"
# shellcheck source=../../shared/compute.sh
source "$LAB_DIR/../shared/compute.sh"

# --- Direccionamiento ----------------------------------------------------------
HUB_PREFIX="10.10.0.0/16"
HUB_SUBNET_PREFIX="10.10.1.0/24"
HUB_IP="10.10.1.10"
SPOKE_PREFIX="10.20.0.0/16"
SPOKE_SUBNET_PREFIX="10.20.1.0/24"
SPOKE_IP="10.20.1.10"

# --- Nombres fijos -------------------------------------------------------------
VNET_HUB="vnet-hub"
VNET_SPOKE="vnet-spoke"
SUBNET_HUB="snet-hub"
SUBNET_SPOKE="snet-spoke"
NSG_HUB="nsg-hub"
NSG_SPOKE="nsg-spoke"
RT_HUB="rt-hub-diagnostico"
VM_HUB="vm-hub"
VM_SPOKE="vm-spoke"
NIC_HUB="nic-hub"
NIC_SPOKE="nic-spoke"
NW_RG="NetworkWatcherRG" # Grupo compartido de la suscripción: la limpieza no lo elimina
CM_PREFIX="cm-az305-2a-"

# --- Cambios temporales que introducen las pruebas -----------------------------
NSG_RULE="deny-http-from-hub"
UDR_ROUTE="blackhole-web"

# Regiones de respaldo cuando la suscripción no declara regiones permitidas
FALLBACK_REGIONS=(eastus westus2 eastus2 westus3 centralus)

load_config() {
  load_state
  : "${RG_PREFIX:=rg-az305-2a}"
  : "${LOCATION:=eastus}"        # Región del hub
  : "${LOCATION_SPOKE:=westus2}" # Región del spoke (debe ser distinta)
  : "${VM_SIZE_HUB:=}"           # Vacío: el despliegue elige uno disponible
  : "${VM_SIZE_SPOKE:=}"
  : "${VM_IMAGE:=Canonical:0001-com-ubuntu-server-jammy:22_04-lts-gen2:latest}"
  : "${VM_ADMIN:=azureuser}"
  RG="$RG_PREFIX-hubspoke"
}

set_names() {
  LAW_NAME="law-az305-2a-$SUFFIX"
  CM_NAME="$CM_PREFIX$SUFFIX"
  WEB_MARKER="AZ305-2A-$SUFFIX-web"
}

require_deployment() {
  load_config
  recover_suffix "$RG"
  [[ -n "${SUFFIX:-}" ]] || die "No hay despliegue. Ejecuta primero ./scripts/01-deploy.sh"
  set_names
  rg_exists "$RG" && exists az vm show -g "$RG" -n "$VM_HUB" &&
    exists az vm show -g "$RG" -n "$VM_SPOKE" ||
    die "El despliegue no está completo. Ejecuta ./scripts/01-deploy.sh hasta ver 'Despliegue completado'."
  # La región del Connection Monitor es la del hub
  LOCATION="$(az group show --name "$RG" --query location -o tsv)"
  exists az network watcher connection-monitor show -l "$LOCATION" -n "$CM_NAME" ||
    die "El despliegue no está completo: falta $CM_NAME. Ejecuta ./scripts/01-deploy.sh"
}

vnet_id() { az network vnet show -g "$RG" -n "$1" --query id -o tsv; }
vm_id() { az vm show -g "$RG" -n "$1" --query id -o tsv; }

# --- Cambios temporales (idempotentes) -----------------------------------------
nsg_rule_count() {
  az network nsg rule list -g "$RG" --nsg-name "$NSG_SPOKE" \
    --query "length([?name=='$NSG_RULE'])" -o tsv
}

add_nsg_block() {
  local n
  n="$(nsg_rule_count)" || return 1
  [[ "$n" == "0" ]] || return 0
  az network nsg rule create -g "$RG" --nsg-name "$NSG_SPOKE" -n "$NSG_RULE" \
    --priority 100 --direction Inbound --access Deny --protocol Tcp \
    --source-address-prefixes "$HUB_SUBNET_PREFIX" --source-port-ranges '*' \
    --destination-address-prefixes "$SPOKE_IP" --destination-port-ranges 80 -o none
}

remove_nsg_block() {
  local n
  n="$(nsg_rule_count)" || return 1
  [[ "$n" != "0" ]] || return 0
  az network nsg rule delete -g "$RG" --nsg-name "$NSG_SPOKE" -n "$NSG_RULE" -o none
}

udr_count() {
  az network route-table route list -g "$RG" --route-table-name "$RT_HUB" \
    --query "length([?name=='$UDR_ROUTE'])" -o tsv
}

# Ruta /32 hacia la VM web sin siguiente salto: Azure descarta el tráfico
add_udr_block() {
  az network route-table route create -g "$RG" --route-table-name "$RT_HUB" -n "$UDR_ROUTE" \
    --address-prefix "$SPOKE_IP/32" --next-hop-type None -o none
}

remove_udr_block() {
  local n
  n="$(udr_count)" || return 1
  [[ "$n" != "0" ]] || return 0
  az network route-table route delete -g "$RG" --route-table-name "$RT_HUB" -n "$UDR_ROUTE" -o none
}
