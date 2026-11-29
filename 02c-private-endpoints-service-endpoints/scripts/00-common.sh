#!/usr/bin/env bash
# Configuración y funciones del Laboratorio 02C. No se ejecuta directamente.
# Las variables definidas aquí las usan los scripts que cargan este archivo.
# shellcheck disable=SC2034
set -Eeuo pipefail

LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LAB_TAG="az305-lab02c"
STATE_VARS=(SUFFIX RG_PREFIX LOCATION VM_SIZE VM_IMAGE)
# shellcheck source=../../shared/common.sh
source "$LAB_DIR/../shared/common.sh"
# shellcheck source=../../shared/compute.sh
source "$LAB_DIR/../shared/compute.sh"

# --- Red -----------------------------------------------------------------------
VNET="vnet-paas"
VNET_PREFIX="10.30.0.0/16"
SUBNET_APP="snet-app"
SUBNET_APP_PREFIX="10.30.1.0/24"
SUBNET_PE="snet-pe"
SUBNET_PE_PREFIX="10.30.2.0/24"
NSG_APP="nsg-app"
NATGW="natgw-app"
VM="vm-app"
NIC="nic-app"
VM_IP="10.30.1.10"

# --- Servicios PaaS ------------------------------------------------------------
SQL_DB="labdb"
CONTAINER="datos"
VNET_RULE="allow-snet-app"
PE_BLOB="pe-blob"
PE_SQL="pe-sql"
ZONE_BLOB="privatelink.blob.core.windows.net"
ZONE_SQL="privatelink.database.windows.net"
DNS_LINK="link-vnet-paas"
BLOB_ROLE="Storage Blob Data Contributor"

# --- Cambios temporales --------------------------------------------------------
NSG_RULE="deny-storage-public"
FW_RULE="temporal-cloudshell"

# Regiones de respaldo cuando la suscripción no declara regiones permitidas
FALLBACK_REGIONS=(centralus eastus2 westus3 eastus westus2)

load_config() {
  load_state
  : "${RG_PREFIX:=rg-az305-2c}"
  : "${LOCATION:=centralus}"
  : "${VM_SIZE:=}" # Vacío: el despliegue elige uno disponible
  : "${VM_IMAGE:=Canonical:0001-com-ubuntu-server-jammy:22_04-lts-gen2:latest}"
  : "${VM_ADMIN:=azureuser}"
  RG="$RG_PREFIX-paas"
}

set_names() {
  SQL_SERVER="sql-az305-2c-$SUFFIX"
  SQL_USER="vm-az305-2c-$SUFFIX"
  ST_APP="stapp2c$SUFFIX"
  ST_EXT="stext2c$SUFFIX" # Representa la cuenta de un tercero
  SQL_HOST="$SQL_SERVER.database.windows.net"
  BLOB_HOST="$ST_APP.blob.core.windows.net"
}

rg_tag() { # nombre del tag
  az group show --name "$RG" --query "tags.$1" -o tsv
}

require_deployment() {
  load_config
  recover_suffix "$RG"
  [[ -n "${SUFFIX:-}" ]] || die "No hay despliegue. Ejecuta primero ./scripts/01-deploy.sh"
  set_names
  rg_exists "$RG" && [[ "$(rg_tag deploy)" == "completo" ]] ||
    die "El despliegue no está completo. Ejecuta ./scripts/01-deploy.sh hasta ver 'Despliegue completado'."
}

# --- Cliente SQL en Cloud Shell ------------------------------------------------
SQL_TMP=""

sql_client_setup() {
  # En Cloud Shell, sqlcmd puede estar instalado fuera del PATH
  local tools="${MSSQL_BIN:-/opt/mssql-tools18/bin}" token
  if ! command -v sqlcmd >/dev/null && [[ -x "$tools/sqlcmd" ]]; then PATH="$PATH:$tools"; fi
  command -v sqlcmd >/dev/null || die "No se encontró sqlcmd en Cloud Shell."
  if sqlcmd --version >/dev/null 2>&1; then # go-sqlcmd
    SQL_AUTH=(--authentication-method=ActiveDirectoryAzCli)
  else # sqlcmd ODBC: token en archivo UTF-16LE
    token="$(az account get-access-token --resource https://database.windows.net/ \
      --query accessToken -o tsv)" ||
      die "No se obtuvo token para Azure SQL. Ejecuta: az login --use-device-code"
    SQL_TMP="$(mktemp -d)"
    (umask 077; printf '%s' "$token" | iconv -f ascii -t UTF-16LE >"$SQL_TMP/token")
    SQL_AUTH=(-G -P "$SQL_TMP/token")
  fi
}

cloud_sql() { # consulta desde Cloud Shell con tu identidad
  sqlcmd -S "tcp:$SQL_HOST,1433" -d "$SQL_DB" "${SQL_AUTH[@]}" -b -l 30 -t 60 -h -1 -W -Q "$1" 2>&1
}

# --- Estado de la red (idempotente) --------------------------------------------
sql_public() { # true | false
  az sql server update -g "$RG" -n "$SQL_SERVER" --enable-public-network "$1" -o none
}

storage_public() { # Enabled | Disabled
  az storage account update -g "$RG" -n "$ST_APP" --public-network-access "$1" -o none
}

endpoint_count() {
  az network vnet subnet show -g "$RG" --vnet-name "$VNET" -n "$SUBNET_APP" \
    --query "length(serviceEndpoints || \`[]\`)" -o tsv
}

sql_rule_count() {
  az sql server vnet-rule list -g "$RG" -s "$SQL_SERVER" \
    --query "length([?name=='$VNET_RULE'])" -o tsv
}

storage_rule_count() {
  az storage account network-rule list -g "$RG" --account-name "$ST_APP" \
    --query "length(virtualNetworkRules || \`[]\`)" -o tsv
}

enable_service_endpoints() {
  local n
  az network vnet subnet update -g "$RG" --vnet-name "$VNET" -n "$SUBNET_APP" \
    --service-endpoints Microsoft.Storage Microsoft.Sql -o none
  n="$(storage_rule_count)" || return 1
  [[ "$n" != "0" ]] ||
    az storage account network-rule add -g "$RG" --account-name "$ST_APP" \
      --vnet-name "$VNET" --subnet "$SUBNET_APP" -o none
  n="$(sql_rule_count)" || return 1
  [[ "$n" != "0" ]] ||
    az sql server vnet-rule create -g "$RG" -s "$SQL_SERVER" -n "$VNET_RULE" \
      --vnet-name "$VNET" --subnet "$SUBNET_APP" -o none
}

remove_service_endpoints() {
  local n
  n="$(sql_rule_count)" || return 1
  [[ "$n" == "0" ]] ||
    az sql server vnet-rule delete -g "$RG" -s "$SQL_SERVER" -n "$VNET_RULE" -o none
  n="$(storage_rule_count)" || return 1
  [[ "$n" == "0" ]] ||
    az storage account network-rule remove -g "$RG" --account-name "$ST_APP" \
      --vnet-name "$VNET" --subnet "$SUBNET_APP" -o none
  n="$(endpoint_count)" || return 1
  [[ "$n" == "0" ]] ||
    az network vnet subnet update -g "$RG" --vnet-name "$VNET" -n "$SUBNET_APP" \
      --remove serviceEndpoints -o none
}

dns_record_exists() { # zona nombre
  local n
  n="$(az network private-dns record-set a list -g "$RG" -z "$1" \
    --query "length([?name=='$2'])" -o tsv)" || return 1
  [[ "$n" == "1" ]]
}

# ensure_private_endpoint <nombre> <id del recurso> <subrecurso> <zona DNS>
ensure_private_endpoint() {
  local name="$1" target="$2" group="$3" zone="$4" record vnet_id groups
  record="${target##*/}"
  exists az network private-dns zone show -g "$RG" -n "$zone" ||
    az network private-dns zone create -g "$RG" -n "$zone" -o none
  if ! exists az network private-dns link vnet show -g "$RG" -z "$zone" -n "$DNS_LINK"; then
    vnet_id="$(az network vnet show -g "$RG" -n "$VNET" --query id -o tsv)"
    az network private-dns link vnet create -g "$RG" -z "$zone" -n "$DNS_LINK" \
      --virtual-network "$vnet_id" --registration-enabled false -o none
  fi
  exists az network private-endpoint show -g "$RG" -n "$name" ||
    az network private-endpoint create -g "$RG" -n "$name" -l "$LOCATION" \
      --vnet-name "$VNET" --subnet "$SUBNET_PE" --private-connection-resource-id "$target" \
      --group-id "$group" --connection-name "conn-$name" -o none
  # "dns-zone-group show" puede terminar con éxito aunque el grupo no exista: se cuenta con "list"
  groups="$(az network private-endpoint dns-zone-group list -g "$RG" --endpoint-name "$name" \
    --query "length(@)" -o tsv)"
  if [[ "$groups" == "0" ]]; then
    az network private-endpoint dns-zone-group create -g "$RG" --endpoint-name "$name" -n default \
      --private-dns-zone "$zone" --zone-name "${group,,}" -o none
  fi
  wait_until "registro DNS privado de $record" 12 10 dns_record_exists "$zone" "$record" ||
    die "La zona $zone no tiene el registro A de $record."
}

create_private_endpoints() {
  local storage_id sql_id
  storage_id="$(az storage account show -g "$RG" -n "$ST_APP" --query id -o tsv)"
  sql_id="$(az sql server show -g "$RG" -n "$SQL_SERVER" --query id -o tsv)"
  ensure_private_endpoint "$PE_BLOB" "$storage_id" blob "$ZONE_BLOB"
  ensure_private_endpoint "$PE_SQL" "$sql_id" sqlServer "$ZONE_SQL"
}

# Quita los private endpoints y desvincula las zonas para volver a resolver la IP pública
remove_private_endpoints() {
  local name zone
  for name in "$PE_BLOB" "$PE_SQL"; do
    if exists az network private-endpoint show -g "$RG" -n "$name"; then
      info "Quitando $name"
      az network private-endpoint delete -g "$RG" -n "$name" -o none
    fi
  done
  for zone in "$ZONE_BLOB" "$ZONE_SQL"; do
    if exists az network private-dns link vnet show -g "$RG" -z "$zone" -n "$DNS_LINK"; then
      az network private-dns link vnet delete -g "$RG" -z "$zone" -n "$DNS_LINK" --yes -o none
    fi
  done
}

nsg_rule_count() {
  az network nsg rule list -g "$RG" --nsg-name "$NSG_APP" \
    --query "length([?name=='$NSG_RULE'])" -o tsv
}

add_storage_block() {
  local n
  n="$(nsg_rule_count)" || return 1
  [[ "$n" == "0" ]] || return 0
  az network nsg rule create -g "$RG" --nsg-name "$NSG_APP" -n "$NSG_RULE" \
    --priority 100 --direction Outbound --access Deny --protocol Tcp \
    --source-address-prefixes VirtualNetwork --source-port-ranges '*' \
    --destination-address-prefixes Storage --destination-port-ranges 443 -o none
}

remove_storage_block() {
  local n
  n="$(nsg_rule_count)" || return 1
  [[ "$n" != "0" ]] || return 0
  az network nsg rule delete -g "$RG" --nsg-name "$NSG_APP" -n "$NSG_RULE" -o none
}
