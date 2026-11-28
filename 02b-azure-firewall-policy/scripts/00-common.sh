#!/usr/bin/env bash
# Configuración y funciones del Laboratorio 02B. No se ejecuta directamente.
# Las variables definidas aquí las usan los scripts que cargan este archivo.
# shellcheck disable=SC2034
set -Eeuo pipefail

LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LAB_TAG="az305-lab02b"
STATE_VARS=(SUFFIX RG_PREFIX LOCATION VM_SIZE VM_IMAGE)
# shellcheck source=../../shared/common.sh
source "$LAB_DIR/../shared/common.sh"

# --- Direccionamiento ----------------------------------------------------------
HUB_PREFIX="10.0.0.0/16"
FW_SUBNET_PREFIX="10.0.1.0/26"
CLIENT_VNET_PREFIX="10.1.0.0/16"
CLIENT_SUBNET_PREFIX="10.1.1.0/24"
CLIENT_IP="10.1.1.10"
WEB_VNET_PREFIX="10.2.0.0/16"
WEB_SUBNET_PREFIX="10.2.1.0/24"
WEB_IP="10.2.1.10"

# --- Destinos de prueba (ninguno debe estar alojado en Azure: ver README) ------
FQDN_ALLOWED="www.google.com"           # La política hija lo permite
FQDN_PARENT_DENY="www.wikipedia.org"    # La hija lo permite, la padre lo deniega
FQDN_DEFAULT_DENY="www.kernel.org"      # Ninguna regla: denegación por defecto
FQDN_EGRESS_IP="api.ipify.org"          # Devuelve la IP pública de salida
FQDN_THREAT="testmaliciousdomain.eastus.cloudapp.azure.com" # Prueba de Threat Intelligence

# --- Grupos de reglas (prioridad: número menor = se evalúa antes) --------------
# La hija usa prioridades "mejores" que la padre a propósito: aun así, la padre gana.
RCG_CORP_NET="rcg-corp-network"      # 400
RCG_CORP_APP="rcg-corp-application"  # 500
RCG_PROD_DNAT="rcg-prod-dnat"        # 100
RCG_PROD_NET="rcg-prod-network"      # 150
RCG_PROD_APP="rcg-prod-application"  # 200
COL_CORP_PLATFORM="net-corp-allow-platform"
COL_CORP_DENY="app-corp-deny"
COL_PROD_DNAT="nat-prod-inbound"
COL_PROD_NET="net-prod-allow"
COL_PROD_APP="app-prod-allow"
RULE_DNAT="dnat-web-http"

load_config() {
  load_state
  : "${RG_PREFIX:=rg-az305-2b}"
  : "${LOCATION:=eastus}"
  : "${VM_SIZE:=}" # Vacío: el despliegue elige uno disponible en tu suscripción
  : "${VM_IMAGE:=Canonical:0001-com-ubuntu-server-jammy:22_04-lts-gen2:latest}"
  : "${VM_ADMIN:=azureuser}"
  RG="$RG_PREFIX-hubspoke"
}

set_names() {
  LAW_NAME="law-az305-2b-$SUFFIX"
  FW_NAME="afw-hub"
  PIP_NAME="pip-afw-hub"
  POL_PARENT="afwp-corp-base"
  POL_CHILD="afwp-prod-child"
  RT_NAME="rt-spokes-via-afw"
  VM_CLIENT="vm-client"
  VM_WEB="vm-web"
  NIC_CLIENT="nic-client"
  NIC_WEB="nic-web"
  WEB_MARKER="AZ305-2B-$SUFFIX-web"
}

require_deployment() {
  load_config
  recover_suffix "$RG"
  [[ -n "${SUFFIX:-}" ]] || die "No hay despliegue. Ejecuta primero ./scripts/01-deploy.sh"
  set_names
  rg_exists "$RG" && exists az network firewall show -g "$RG" -n "$FW_NAME" &&
    exists az vm show -g "$RG" -n "$VM_CLIENT" && exists az vm show -g "$RG" -n "$VM_WEB" ||
    die "El despliegue no está completo. Ejecuta ./scripts/01-deploy.sh hasta ver 'Despliegue completado'."
}

require_extension() { # nombre
  az extension show --name "$1" -o none 2>/dev/null ||
    az extension add --name "$1" --only-show-errors -o none
}

# --- Región y tamaño de VM (suscripciones con restricciones) -------------------
# Tamaños x64 pequeños, en orden de preferencia
VM_CANDIDATES=(Standard_B2ats_v2 Standard_B2ts_v2 Standard_B2als_v2 Standard_B2ls_v2
  Standard_B1s Standard_B1ms Standard_B2s Standard_DS1_v2 Standard_D2as_v4
  Standard_D2as_v5 Standard_D2s_v3 Standard_D2s_v5)

# Regiones permitidas por Azure Policy (por ejemplo, Azure for Students).
# Imprime una por línea; no imprime nada si no hay una política de ese tipo.
allowed_regions() {
  az policy assignment list \
    --query "[].[parameters.listOfAllowedLocations.value, parameters.allowedLocations.value][][]" \
    -o tsv | tr '[:upper:]' '[:lower:]' | sort -u
}

# free_vcpus <tabla de uso> <nombre de cuota>: vCPU libres; vacío si la cuota no aparece
free_vcpus() {
  awk -v name="$2" 'tolower($1) == tolower(name) { print $3 - $2; exit }' <<<"$1"
}

# pick_vm_size <región> <VM que faltan> <tamaños...>: imprime el primero disponible y con cuota
pick_vm_size() {
  local region="$1" count="$2" skus usage size family vcpus needed regional per_family
  shift 2
  skus="$(az vm list-skus -l "$region" --resource-type virtualMachines \
    --query "[?!(restrictions[?type=='Location'])].[name, family, (capabilities[?name=='vCPUs'].value)[0]]" \
    -o tsv)" || die "No se pudieron consultar los tamaños de VM en $region."
  usage="$(az vm list-usage -l "$region" --query "[].[name.value, currentValue, limit]" -o tsv)" ||
    die "No se pudo consultar la cuota de vCPU en $region."
  regional="$(free_vcpus "$usage" cores)"
  [[ -n "$regional" ]] || die "No se encontró la cuota regional de vCPU en $region."
  for size in "$@"; do
    family="" vcpus=""
    read -r _ family vcpus <<<"$(awk -v size="$size" '$1 == size { print; exit }' <<<"$skus")" || true
    [[ "$vcpus" =~ ^[0-9]+$ ]] || continue
    needed=$((vcpus * count))
    per_family="$(free_vcpus "$usage" "$family")"
    if ((needed > regional)) || { [[ -n "$per_family" ]] && ((needed > per_family)); }; then
      info "$region: $size existe, pero falta cuota (se necesitan $needed vCPU)" >&2
      continue
    fi
    printf '%s' "$size"
    return 0
  done
  info "$region: ningún tamaño candidato está disponible con la cuota actual" >&2
  return 1
}

# --- Consultas -----------------------------------------------------------------
fw_prop() { az network firewall show -g "$RG" -n "$FW_NAME" --query "$1" -o tsv; }

policy_prop() { # política JMESPath
  az network firewall policy show -g "$RG" -n "$1" --query "$2" -o tsv
}

fw_private_ip() { fw_prop "ipConfigurations[0].privateIPAddress"; }

fw_public_ip() {
  az network public-ip show -g "$RG" -n "$PIP_NAME" --query ipAddress -o tsv
}

# run_in_vm <vm> <script>: ejecuta un script en la VM (Run Command) y devuelve su salida
run_in_vm() {
  az vm run-command invoke -g "$RG" -n "$1" --command-id RunShellScript \
    --scripts "$2" --query "value[0].message" -o tsv
}

# --- Reglas de Firewall Policy (idempotentes) ----------------------------------
ensure_rcg() { # política grupo prioridad
  exists az network firewall policy rule-collection-group show \
    -g "$RG" --policy-name "$1" -n "$2" ||
    az network firewall policy rule-collection-group create \
      -g "$RG" --policy-name "$1" -n "$2" --priority "$3" -o none
}

collection_count() { # política grupo colección
  az network firewall policy rule-collection-group show -g "$RG" --policy-name "$1" -n "$2" \
    --query "length(ruleCollections[?name=='$3'] || \`[]\`)" -o tsv
}

rule_count() { # política grupo colección regla
  az network firewall policy rule-collection-group show -g "$RG" --policy-name "$1" -n "$2" \
    --query "length((ruleCollections[?name=='$3'].rules[] || \`[]\`)[?name=='$4'])" -o tsv
}

# ensure_filter_rule <política> <grupo> <colección> <prioridad> <Allow|Deny> <regla> <tipo> <args...>
# Crea la colección con su primera regla o agrega la regla si falta.
ensure_filter_rule() {
  local policy="$1" rcg="$2" col="$3" prio="$4" action="$5" rule="$6" type="$7" n
  shift 7
  n="$(collection_count "$policy" "$rcg" "$col")" || return 1
  if [[ "$n" == "0" ]]; then
    az network firewall policy rule-collection-group collection add-filter-collection \
      -g "$RG" --policy-name "$policy" --rcg-name "$rcg" -n "$col" \
      --collection-priority "$prio" --action "$action" \
      --rule-name "$rule" --rule-type "$type" "$@" -o none
    return
  fi
  n="$(rule_count "$policy" "$rcg" "$col" "$rule")" || return 1
  [[ "$n" == "0" ]] || return 0
  az network firewall policy rule-collection-group collection rule add \
    -g "$RG" --policy-name "$policy" --rcg-name "$rcg" --collection-name "$col" \
    -n "$rule" --rule-type "$type" "$@" -o none
}

remove_rule() { # política grupo colección regla
  local n
  n="$(rule_count "$1" "$2" "$3" "$4")" || return 1
  [[ "$n" != "0" ]] || return 0
  az network firewall policy rule-collection-group collection rule remove \
    -g "$RG" --policy-name "$1" --rcg-name "$2" --collection-name "$3" -n "$4" -o none
}

# IP pública desde la que se probará la regla DNAT (la de esta sesión de Cloud Shell)
my_source_ip() {
  local ip="${MY_IP:-}"
  if [[ -z "$ip" ]]; then
    ip="$(curl -4 -fsS -m 10 "https://$FQDN_EGRESS_IP" ||
      curl -4 -fsS -m 10 https://ifconfig.me/ip || true)"
  fi
  [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}(/(2[4-9]|3[0-2]))?$ ]] ||
    die "No pude obtener tu IP pública. Exporta MY_IP (IPv4 o rango /24 a /32)."
  printf '%s' "$ip"
}

# ensure_dnat_rule <ip de origen>: publica la web solo para esa IP
ensure_dnat_rule() {
  local source_ip="$1" n current public_ip
  public_ip="$(fw_public_ip)" || return 1
  n="$(collection_count "$POL_CHILD" "$RCG_PROD_DNAT" "$COL_PROD_DNAT")" || return 1
  if [[ "$n" == "0" ]]; then
    az network firewall policy rule-collection-group collection add-nat-collection \
      -g "$RG" --policy-name "$POL_CHILD" --rcg-name "$RCG_PROD_DNAT" -n "$COL_PROD_DNAT" \
      --collection-priority 100 --action DNAT --rule-name "$RULE_DNAT" \
      --ip-protocols TCP --source-addresses "$source_ip" \
      --destination-addresses "$public_ip" --destination-ports 80 \
      --translated-address "$WEB_IP" --translated-port 80 -o none
    return
  fi
  current="$(az network firewall policy rule-collection-group show -g "$RG" \
    --policy-name "$POL_CHILD" -n "$RCG_PROD_DNAT" \
    --query "(ruleCollections[?name=='$COL_PROD_DNAT'].rules[])[0].sourceAddresses[0]" -o tsv)" ||
    return 1
  [[ "$current" != "$source_ip" ]] || return 0
  info "Tu IP pública cambió: actualizando el origen de la regla DNAT"
  az network firewall policy rule-collection-group collection rule update \
    -g "$RG" --policy-name "$POL_CHILD" --rcg-name "$RCG_PROD_DNAT" \
    --collection-name "$COL_PROD_DNAT" -n "$RULE_DNAT" \
    --source-addresses "$source_ip" -o none
}
