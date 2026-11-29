#!/usr/bin/env bash
# Pruebas del Laboratorio 02C. Uso: ./scripts/02-test.sh <subcomando>
# shellcheck source=00-common.sh
source "$(dirname "${BASH_SOURCE[0]}")/00-common.sh"
# shellcheck source=../../shared/testing.sh
source "$LAB_DIR/../shared/testing.sh"

: "${PROBE_TRIES:=12}"
: "${PROBE_WAIT:=20}"
: "${EXFIL_WAIT:=180}"
VM_PROBE="/usr/local/bin/az305-probe"
BLOCK_ACTIVE="no"

# Retira la regla temporal y el token de Cloud Shell aunque una prueba se interrumpa
on_exit() {
  if [[ "$BLOCK_ACTIVE" == "si" ]]; then
    remove_storage_block || warn "Quedó la regla $NSG_RULE: repite la prueba exfiltration."
  fi
  [[ -z "$SQL_TMP" ]] || rm -rf "$SQL_TMP"
}
trap on_exit EXIT

usage() {
  cat <<'MSG'
Uso: ./scripts/02-test.sh <subcomando>
  baseline          Sin endpoints: Azure SQL y Storage rechazan a la VM
  service-endpoint  Acceso por Service Endpoint hacia el endpoint público
  private-endpoint  Migración a Private Endpoint y acceso público deshabilitado
  exfiltration      Bloqueo de la salida a otras cuentas (requiere private-endpoint)
  all               Todas las anteriores, en ese orden
MSG
}

# --- Sondas desde la VM --------------------------------------------------------
field() { sed -n "s/^$2|//p" <<<"$1" | tail -n 1 | tr -d '\r'; }

blob_value() { # salida cuenta -> "código [error]"
  local v
  v="$(field "$1" "BLOB|$2")"
  v="${v//|/ }"
  printf '%s' "${v% }"
}

# probe_all: deja OBS_DNS_BLOB, OBS_DNS_SQL, OBS_BLOB, OBS_SQL, OBS_SQL_CLIENT y OBS_EXT
probe_all() {
  local out sql
  out="$(run_in_vm "$VM" "$VM_PROBE dns $BLOB_HOST
$VM_PROBE dns $SQL_HOST
$VM_PROBE blob $ST_APP
$VM_PROBE sql $SQL_SERVER
$VM_PROBE blob $ST_EXT")"
  OBS_DNS_BLOB="$(field "$out" "DNS|$BLOB_HOST")"
  OBS_DNS_SQL="$(field "$out" "DNS|$SQL_HOST")"
  OBS_BLOB="$(blob_value "$out" "$ST_APP")"
  sql="$(field "$out" SQL)"
  OBS_SQL="${sql%%|*}"
  OBS_SQL_CLIENT="${sql#*|}"
  OBS_EXT="$(blob_value "$out" "$ST_EXT")"
  [[ -n "$OBS_DNS_BLOB" && -n "$OBS_BLOB" && -n "$OBS_SQL" && -n "$OBS_EXT" ]] ||
    die "La VM no devolvió el resultado de las sondas: $out"
}

# check_access <momento> <dns> <blob> <sql> <cuenta externa>
check_access() {
  local i
  for ((i = 1; i <= PROBE_TRIES; i++)); do
    probe_all
    [[ "$OBS_DNS_BLOB|$OBS_DNS_SQL|$OBS_BLOB|$OBS_SQL|$OBS_EXT" != "$2|$2|$3|$4|$5" ]] || break
    info "Aún DNS=$OBS_DNS_BLOB/$OBS_DNS_SQL blob=$OBS_BLOB sql=$OBS_SQL externa=$OBS_EXT ($i/$PROBE_TRIES)"
    sleep "$PROBE_WAIT"
  done
  check "$1: DNS de la cuenta de almacenamiento (desde la VM)" "$2" "$OBS_DNS_BLOB"
  check "$1: DNS del servidor SQL (desde la VM)" "$2" "$OBS_DNS_SQL"
  check "$1: subir un blob a la cuenta de la aplicación" "$3" "$OBS_BLOB"
  check "$1: consulta a Azure SQL" "$4" "$OBS_SQL"
  check "$1: subir un blob a la cuenta de un tercero" "$5" "$OBS_EXT"
}

# --- Configuración en Azure ----------------------------------------------------
public_access() { # sql | storage
  if [[ "$1" == "sql" ]]; then
    az sql server show -g "$RG" -n "$SQL_SERVER" --query publicNetworkAccess -o tsv
  else
    az storage account show -g "$RG" -n "$ST_APP" --query publicNetworkAccess -o tsv
  fi
}

# check_config <momento> <acceso público> <endpoints en la subred> <reglas VNet por servicio>
check_config() {
  check "$1: acceso de red público de Azure SQL" "$2" "$(public_access sql)"
  check "$1: acceso de red público de Storage" "$2" "$(public_access storage)"
  check "$1: service endpoints en $SUBNET_APP" "$3" "$(endpoint_count)"
  check "$1: reglas de VNet en Azure SQL" "$4" "$(sql_rule_count)"
  check "$1: reglas de VNet en Storage" "$4" "$(storage_rule_count)"
}

route_present() { # tipo de siguiente salto -> si | no
  local n
  n="$(az network nic show-effective-route-table -g "$RG" -n "$NIC" \
    --query "length(value[?state=='Active' && nextHopType=='$1'])" -o tsv)"
  [[ "$n" =~ ^[1-9] ]] && echo si || echo no
}

cloud_dns_class() { # nombre -> publica | privada | sin respuesta (desde Cloud Shell)
  python3 -c 'import ipaddress, socket, sys
try:
    ip = socket.gethostbyname(sys.argv[1])
except OSError:
    print("sin respuesta")
else:
    print("privada" if ipaddress.ip_address(ip).is_private else "publica")' "$1"
}

# --- 1. Línea base -------------------------------------------------------------
test_baseline() {
  start_test "Línea base: sin endpoints, los servicios rechazan a la VM"
  remove_storage_block
  # Las reglas de red de Azure SQL solo se cambian con el acceso público habilitado
  storage_public Enabled
  sql_public true
  remove_private_endpoints
  remove_service_endpoints
  check_config "Línea base" Enabled 0 0
  check "Línea base: acción por defecto del firewall de Storage" "Deny" \
    "$(az storage account show -g "$RG" -n "$ST_APP" --query networkRuleSet.defaultAction -o tsv)"
  check_access "Línea base" publica "403 AuthorizationFailure" FIREWALL 201
  finish_test 01-baseline.txt
}

# --- 2. Service Endpoint -------------------------------------------------------
test_service_endpoint() {
  start_test "Service Endpoint: acceso al endpoint público solo desde la subred"
  remove_storage_block
  remove_private_endpoints
  storage_public Enabled
  sql_public true
  info "Habilitando service endpoints y reglas de VNet"
  enable_service_endpoints
  check_config "Service Endpoint" Enabled 2 1
  check_access "Service Endpoint" publica 201 OK 201
  check "Service Endpoint: ruta VirtualNetworkServiceEndpoint en la NIC" "si" \
    "$(route_present VirtualNetworkServiceEndpoint)"
  note "Dirección de origen que ve Azure SQL: $OBS_SQL_CLIENT"
  note "El nombre sigue resolviendo a una IP pública y la subred también alcanza cuentas de terceros."
  finish_test 02-service-endpoint.txt
}

# --- 3. Private Endpoint -------------------------------------------------------
endpoint_status() { # private endpoint
  az network private-endpoint show -g "$RG" -n "$1" \
    --query "privateLinkServiceConnections[0].privateLinkServiceConnectionState.status" -o tsv
}

CLOUD_SQL_STATE=""
cloud_sql_blocked() {
  local out
  if out="$(cloud_sql "SET NOCOUNT ON; SELECT 1;")"; then
    CLOUD_SQL_STATE="conectado"
  elif grep -qiE 'public network (access|interface)' <<<"$out"; then
    CLOUD_SQL_STATE="rechazado: acceso público deshabilitado"
    return 0
  else
    CLOUD_SQL_STATE="otro error: $(head -c 200 <<<"$out" | tr '\n' ' ')"
  fi
  return 1
}

test_private_endpoint() {
  start_test "Private Endpoint: migración y cierre del acceso público"
  remove_storage_block
  info "Punto de partida: Service Endpoint en funcionamiento"
  storage_public Enabled
  sql_public true
  enable_service_endpoints
  info "Creando private endpoints y zonas DNS privadas (varios minutos)"
  create_private_endpoints
  check "Conexión privada de Storage" "Approved" "$(endpoint_status "$PE_BLOB")"
  check "Conexión privada de Azure SQL" "Approved" "$(endpoint_status "$PE_SQL")"
  check_config "Convivencia" Enabled 2 1
  check_access "Convivencia" privada 201 OK 201
  # El acceso público no se cierra si la ruta privada todavía no funciona
  if ((FAILED > 0)); then finish_test 03-private-endpoint.txt; fi

  info "Retirando los service endpoints y cerrando el acceso público"
  # En este orden: con el acceso público deshabilitado no se pueden cambiar reglas de red
  remove_service_endpoints
  sql_public false
  storage_public Disabled
  check_config "Acceso público cerrado" Disabled 0 0
  check_access "Acceso público cerrado" privada 201 OK 201
  check "Ruta InterfaceEndpoint en la NIC" "si" "$(route_present InterfaceEndpoint)"
  note "Dirección de origen que ve Azure SQL: $OBS_SQL_CLIENT"
  check "Desde Cloud Shell, DNS de la cuenta de almacenamiento" "publica" \
    "$(cloud_dns_class "$BLOB_HOST")"
  check "Desde Cloud Shell, DNS del servidor SQL" "publica" "$(cloud_dns_class "$SQL_HOST")"
  sql_client_setup
  wait_until "rechazo del acceso público a Azure SQL" "$PROBE_TRIES" "$PROBE_WAIT" cloud_sql_blocked ||
    true
  check "Desde Cloud Shell, conexión a Azure SQL" "rechazado: acceso público deshabilitado" \
    "$CLOUD_SQL_STATE"
  finish_test 03-private-endpoint.txt
}

# --- 4. Exfiltración -----------------------------------------------------------
test_exfiltration() {
  start_test "Exfiltración: Private Endpoint más bloqueo de la salida a Storage público"
  local out="" i sql
  exists az network private-endpoint show -g "$RG" -n "$PE_BLOB" &&
    exists az network private-endpoint show -g "$RG" -n "$PE_SQL" &&
    [[ "$(public_access storage)" == "Disabled" ]] ||
    die "Ejecuta primero ./scripts/02-test.sh private-endpoint"
  remove_storage_block
  check_access "Solo con Private Endpoint" privada 201 OK 201

  info "Programando la sonda dentro de la VM"
  out="$(run_in_vm "$VM" "$VM_PROBE exfil-start $ST_EXT $ST_APP $SQL_SERVER")"
  [[ "$(field "$out" INICIADO)" == "si" ]] || die "No se pudo iniciar la sonda en la VM: $out"
  # Con la salida a Storage bloqueada, Run Command no puede devolver resultados:
  # la VM mide sola y el resultado se lee después de retirar la regla.
  info "Agregando la regla $NSG_RULE durante $EXFIL_WAIT s"
  BLOCK_ACTIVE="si"
  add_storage_block
  sleep "$EXFIL_WAIT"
  info "Retirando la regla"
  remove_storage_block
  BLOCK_ACTIVE="no"
  for ((i = 1; i <= PROBE_TRIES; i++)); do
    out="$(run_in_vm "$VM" "$VM_PROBE exfil-result")"
    [[ "$(field "$out" FIN)" == "pendiente" || -z "$(field "$out" FIN)" ]] || break
    info "Esperando el resultado de la VM ($i/$PROBE_TRIES)"
    sleep "$PROBE_WAIT"
  done
  check "Con la regla: la VM observó el bloqueo" "bloqueo observado" "$(field "$out" FIN)"
  check "Con la regla: subir un blob a la cuenta de un tercero (000 = sin conexión)" "000" \
    "$(blob_value "$out" "$ST_EXT")"
  check "Con la regla: subir un blob por Private Endpoint" "201" "$(blob_value "$out" "$ST_APP")"
  sql="$(field "$out" SQL)"
  check "Con la regla: consulta a Azure SQL por Private Endpoint" "OK" "${sql%%|*}"

  check_access "Regla retirada" privada 201 OK 201
  finish_test 04-exfiltracion.txt
}

run_test() {
  case "$1" in
    baseline) test_baseline ;;
    service-endpoint) test_service_endpoint ;;
    private-endpoint) test_private_endpoint ;;
    exfiltration) test_exfiltration ;;
  esac
}

ALL_TESTS=(baseline service-endpoint private-endpoint exfiltration)

CMD="${1:-}"
case "$CMD" in
  baseline | service-endpoint | private-endpoint | exfiltration | all) ;;
  *) usage; exit 1 ;;
esac

require_login
require_deployment

if [[ "$CMD" == "all" ]]; then
  for t in "${ALL_TESTS[@]}"; do run_test "$t"; done
else
  run_test "$CMD"
fi
