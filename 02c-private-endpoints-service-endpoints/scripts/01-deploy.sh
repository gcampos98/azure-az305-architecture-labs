#!/usr/bin/env bash
# Despliega el Laboratorio 02C: una VM, Azure SQL y Storage con el acceso público cerrado.
# Es idempotente: si se interrumpe, vuelve a ejecutarlo.
# shellcheck source=00-common.sh
source "$(dirname "${BASH_SOURCE[0]}")/00-common.sh"

require_login
# Lo que exportes en esta ejecución tiene prioridad sobre el estado guardado
REQ_LOCATION="${LOCATION:-}"
REQ_VM_SIZE="${VM_SIZE:-}"
load_config
recover_suffix "$RG"
if [[ -z "${SUFFIX:-}" ]]; then SUFFIX="$(new_suffix)"; fi
set_names

TMP_DIR="$(mktemp -d)"
FW_OPEN="no"
cleanup_local() {
  if [[ "$FW_OPEN" == "si" ]]; then
    az sql server firewall-rule delete -g "$RG" -s "$SQL_SERVER" -n "$FW_RULE" -o none ||
      warn "Quedó la regla $FW_RULE en $SQL_SERVER: bórrala o repite el despliegue."
  fi
  rm -rf "$TMP_DIR" ${SQL_TMP:+"$SQL_TMP"}
}
trap cleanup_local EXIT

log "1. Comprobaciones previas (sufijo $SUFFIX)"
warn "VM, NAT Gateway, IP pública, private endpoints y la base de datos generan costo. Limpia el mismo día."
for ns in Microsoft.Network Microsoft.Compute Microsoft.Sql Microsoft.Storage; do
  az provider register --namespace "$ns" --wait -o none
done
load_identity
: "${ADMIN_NAME:=$(az account show --query user.name -o tsv)}"
ALLOWED="$(allowed_regions)" || {
  warn "No se pudieron leer las políticas de región; se continúa sin ese filtro."
  ALLOWED=""
}
[[ -z "$ALLOWED" ]] || info "Regiones permitidas por tu suscripción: $(paste -sd' ' <<<"$ALLOWED")"

log "2. Región con tamaño de VM y Azure SQL disponibles"
if [[ -n "$REQ_VM_SIZE" ]]; then
  SIZES=("$REQ_VM_SIZE")
elif [[ -n "$VM_SIZE" ]]; then
  SIZES=("$VM_SIZE" "${VM_CANDIDATES[@]}")
else
  SIZES=("${VM_CANDIDATES[@]}")
fi
# Errores que significan "esta región no admite crear el servidor"
SQL_REGION_ERRORS='RegionDoesNotAllowProvisioning|ProvisioningDisabled|LocationNotAvailable|not accepting|RequestDisallowedBy'

create_sql_server() { # región
  az sql server create -g "$RG" -n "$SQL_SERVER" -l "$1" \
    --enable-ad-only-auth --external-admin-principal-type User \
    --external-admin-name "$ADMIN_NAME" --external-admin-sid "$ADMIN_OID" \
    --minimal-tls-version 1.2 --enable-public-network true -o none 2>"$TMP_DIR/sql.err"
}

# Nunca se reutiliza un grupo que no sea de este laboratorio
if rg_exists "$RG"; then ensure_rg "$RG" ""; fi

if rg_exists "$RG" && exists az sql server show -g "$RG" -n "$SQL_SERVER"; then
  LOCATION="$(az sql server show -g "$RG" -n "$SQL_SERVER" --query location -o tsv)"
  [[ -z "$REQ_LOCATION" || "$REQ_LOCATION" == "$LOCATION" ]] ||
    die "$SQL_SERVER ya existe en $LOCATION. Para cambiar de región ejecuta antes ./scripts/03-cleanup.sh"
  if ! exists az vm show -g "$RG" -n "$VM"; then
    VM_SIZE="$(pick_vm_size "$LOCATION" 1 "${SIZES[@]}")" ||
      die "No hay tamaño de VM con cuota en $LOCATION."
  fi
else
  if [[ -n "$REQ_LOCATION" ]]; then
    REGIONS=("$REQ_LOCATION")
  else
    others="$ALLOWED"
    [[ -n "$others" ]] || others="$(printf '%s\n' "${FALLBACK_REGIONS[@]}")"
    REGIONS=(centralus)
    while read -r region; do
      [[ -z "$region" || "$region" == "centralus" ]] || REGIONS+=("$region")
    done <<<"$others"
  fi
  CHOSEN=""
  for region in "${REGIONS[@]}"; do
    if [[ -n "$ALLOWED" ]] && ! grep -qx "$region" <<<"$ALLOWED"; then
      info "$region: no está permitida por la política de tu suscripción"
      continue
    fi
    info "Probando $region"
    size="$(pick_vm_size "$region" 1 "${SIZES[@]}")" || continue
    ensure_rg "$RG" "$region"
    if create_sql_server "$region"; then
      CHOSEN="$region" VM_SIZE="$size"
      break
    fi
    if ! grep -qE "$SQL_REGION_ERRORS" "$TMP_DIR/sql.err"; then
      cat "$TMP_DIR/sql.err" >&2
      die "No se pudo crear el servidor SQL."
    fi
    warn "$region no admite crear servidores Azure SQL en tu suscripción."
  done
  [[ -n "$CHOSEN" ]] ||
    die "Ninguna región permite la VM y Azure SQL. Revisa los avisos, exporta LOCATION y repite (o limpia con ./scripts/03-cleanup.sh)."
  LOCATION="$CHOSEN"
fi
info "Región: $LOCATION | Tamaño de VM: ${VM_SIZE:-existente}"
save_state

log "3. Red: VNet, subredes, NSG y salida explícita (NAT Gateway)"
exists az network nsg show -g "$RG" -n "$NSG_APP" ||
  az network nsg create -g "$RG" -n "$NSG_APP" -l "$LOCATION" -o none
exists az network vnet show -g "$RG" -n "$VNET" ||
  az network vnet create -g "$RG" -n "$VNET" -l "$LOCATION" --address-prefixes "$VNET_PREFIX" -o none
exists az network vnet subnet show -g "$RG" --vnet-name "$VNET" -n "$SUBNET_APP" ||
  az network vnet subnet create -g "$RG" --vnet-name "$VNET" -n "$SUBNET_APP" \
    --address-prefixes "$SUBNET_APP_PREFIX" --network-security-group "$NSG_APP" \
    --default-outbound-access false -o none
exists az network vnet subnet show -g "$RG" --vnet-name "$VNET" -n "$SUBNET_PE" ||
  az network vnet subnet create -g "$RG" --vnet-name "$VNET" -n "$SUBNET_PE" \
    --address-prefixes "$SUBNET_PE_PREFIX" --default-outbound-access false -o none
exists az network public-ip show -g "$RG" -n "pip-$NATGW" ||
  az network public-ip create -g "$RG" -n "pip-$NATGW" -l "$LOCATION" --sku Standard \
    --allocation-method Static -o none
exists az network nat gateway show -g "$RG" -n "$NATGW" ||
  az network nat gateway create -g "$RG" -n "$NATGW" -l "$LOCATION" \
    --public-ip-addresses "pip-$NATGW" -o none
az network vnet subnet update -g "$RG" --vnet-name "$VNET" -n "$SUBNET_APP" \
  --nat-gateway "$NATGW" -o none

log "4. Máquina virtual sin IP pública y con identidad administrada"
exists az network nic show -g "$RG" -n "$NIC" ||
  az network nic create -g "$RG" -n "$NIC" -l "$LOCATION" --vnet-name "$VNET" \
    --subnet "$SUBNET_APP" --private-ip-address "$VM_IP" -o none
if ! exists az vm show -g "$RG" -n "$VM"; then
  create_vm "$VM" "$LOCATION" "$VM_SIZE" "${SIZES[*]}" --nics "$NIC" --image "$VM_IMAGE" \
    --assign-identity --admin-username "$VM_ADMIN" --generate-ssh-keys \
    --storage-sku Standard_LRS --os-disk-delete-option Delete ||
    die "No se pudo crear $VM en $LOCATION. Si el error es de capacidad, ejecuta ./scripts/03-cleanup.sh y despliega con otra LOCATION."
  VM_SIZE="$VM_SIZE_USED"
  save_state
fi
VM_PRINCIPAL="$(az vm show -g "$RG" -n "$VM" --query identity.principalId -o tsv)"
[[ -n "$VM_PRINCIPAL" ]] || die "$VM no tiene identidad administrada."

log "5. Cuentas de almacenamiento (sin claves compartidas ni acceso anónimo)"
ensure_storage() { # cuenta acción-por-defecto
  exists az storage account show -g "$RG" -n "$1" ||
    az storage account create -g "$RG" -n "$1" -l "$LOCATION" --sku Standard_LRS --kind StorageV2 \
      --https-only true --min-tls-version TLS1_2 --allow-blob-public-access false \
      --allow-shared-key-access false --public-network-access Enabled --default-action "$2" -o none
  exists az storage container-rm show -g "$RG" --storage-account "$1" -n "$CONTAINER" ||
    az storage container-rm create -g "$RG" --storage-account "$1" -n "$CONTAINER" -o none
}
ensure_storage "$ST_APP" Deny
ensure_storage "$ST_EXT" Allow
assign_vm_role() { # cuenta
  local scope count
  scope="$(az storage account show -g "$RG" -n "$1" --query id -o tsv)"
  count="$(az role assignment list --scope "$scope" --role "$BLOB_ROLE" \
    --query "length([?principalId=='$VM_PRINCIPAL'])" -o tsv)"
  [[ "$count" != "0" ]] ||
    retry 6 20 az role assignment create --role "$BLOB_ROLE" --scope "$scope" \
      --assignee-object-id "$VM_PRINCIPAL" --assignee-principal-type ServicePrincipal -o none
}
assign_vm_role "$ST_APP"
assign_vm_role "$ST_EXT"

log "6. Base de datos Azure SQL (Basic, solo autenticación Microsoft Entra)"
exists az sql db show -g "$RG" -s "$SQL_SERVER" -n "$SQL_DB" ||
  az sql db create -g "$RG" -s "$SQL_SERVER" -n "$SQL_DB" --service-objective Basic \
    --backup-storage-redundancy Local -o none

log "7. Herramientas en la VM (sqlcmd) a través de Run Command"
info "La instalación acepta la licencia de Microsoft para sus herramientas SQL (ACCEPT_EULA=Y)."
PROBE_B64="$(base64 -w0 "$LAB_DIR/scripts/vm-probe.sh")"
INSTALL="cloud-init status --wait >/dev/null 2>&1
LOG=/var/log/az305-tools.log
install_tools() {
  export DEBIAN_FRONTEND=noninteractive
  curl -fsSL -o /tmp/ms-prod.deb https://packages.microsoft.com/config/ubuntu/22.04/packages-microsoft-prod.deb &&
  dpkg -i /tmp/ms-prod.deb &&
  apt-get -o DPkg::Lock::Timeout=300 update &&
  ACCEPT_EULA=Y apt-get -o DPkg::Lock::Timeout=300 install -y mssql-tools18 unixodbc-dev
}
if [ ! -x /opt/mssql-tools18/bin/sqlcmd ]; then install_tools >\$LOG 2>&1; fi
echo $PROBE_B64 | base64 -d >/usr/local/bin/az305-probe && chmod 755 /usr/local/bin/az305-probe
if [ -x /opt/mssql-tools18/bin/sqlcmd ] && [ -x /usr/local/bin/az305-probe ]; then
  echo 'TOOLS|ok'
else
  tail -n 15 \$LOG
fi"
TOOLS_OUTPUT=""
tools_ready() {
  TOOLS_OUTPUT="$(run_in_vm "$VM" "$INSTALL")" || return 1
  grep -q '^TOOLS|ok' <<<"$TOOLS_OUTPUT"
}
if ! wait_until "herramientas en $VM" 3 30 tools_ready; then
  printf 'Última respuesta de %s:\n%s\n' "$VM" "${TOOLS_OUTPUT:-(Run Command no devolvió salida)}" >&2
  die "No se pudieron instalar las herramientas. Revisa la respuesta y repite el despliegue."
fi

log "8. Usuario de base de datos para la identidad de la VM (mínimo privilegio)"
if [[ "$(rg_tag sqluser)" == "ok" ]]; then
  info "Ya estaba creado."
else
  APP_ID="$(run_in_vm "$VM" '/usr/local/bin/az305-probe appid' | sed -n 's/^APPID|//p' | tr -d '\r')"
  [[ "$APP_ID" =~ ^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$ ]] ||
    die "No se obtuvo el identificador de la identidad de $VM."
  sql_client_setup
  MY_IP="$(curl -fsS --max-time 10 https://api.ipify.org)" || die "No se pudo obtener la IP pública."
  open_firewall() {
    az sql server firewall-rule create -g "$RG" -s "$SQL_SERVER" -n "$FW_RULE" \
      --start-ip-address "$1" --end-ip-address "$1" -o none
    FW_OPEN="si"
  }
  # Las reglas de firewall solo se pueden cambiar con el acceso público habilitado
  sql_public true
  info "Abriendo una regla temporal para Cloud Shell"
  open_firewall "$MY_IP"
  SQL_SETUP="SET NOCOUNT ON;
IF OBJECT_ID(N'dbo.lab_probe') IS NULL
  CREATE TABLE dbo.lab_probe(id int IDENTITY PRIMARY KEY, creado datetime2 NOT NULL DEFAULT SYSUTCDATETIME());
DECLARE @sid varbinary(16) = CAST(CAST('$APP_ID' AS uniqueidentifier) AS varbinary(16));
IF EXISTS (SELECT 1 FROM sys.database_principals WHERE name = N'$SQL_USER' AND sid <> @sid)
  DROP USER [$SQL_USER];
IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = N'$SQL_USER')
BEGIN
  DECLARE @cmd nvarchar(max) = N'CREATE USER [$SQL_USER] WITH SID = '
    + CONVERT(nvarchar(100), @sid, 1) + N', TYPE = E;';
  EXEC (@cmd);
END;
GRANT INSERT ON dbo.lab_probe TO [$SQL_USER];
SELECT 'USUARIO-LISTO';"
  SQL_OUTPUT=""
  user_ready() {
    local seen
    SQL_OUTPUT="$(cloud_sql "$SQL_SETUP")" && grep -q 'USUARIO-LISTO' <<<"$SQL_OUTPUT" && return 0
    # Cloud Shell puede salir a Internet con otra IP: Azure SQL la indica en el error
    seen="$(sed -n "s/.*Client with IP address '\([0-9.]*\)'.*/\1/p" <<<"$SQL_OUTPUT" | head -n 1)"
    if [[ -n "$seen" ]]; then open_firewall "$seen"; fi
    return 1
  }
  if ! wait_until "acceso a Azure SQL desde Cloud Shell" 12 30 user_ready; then
    printf '%s\n' "$SQL_OUTPUT" >&2
    die "No se pudo crear el usuario de base de datos."
  fi
  az sql server firewall-rule delete -g "$RG" -s "$SQL_SERVER" -n "$FW_RULE" -o none
  FW_OPEN="no"
  az group update -n "$RG" --set tags.sqluser=ok -o none
fi

az group update -n "$RG" --set tags.deploy=completo -o none
log "Despliegue completado"
info "Región: $LOCATION | VM: $VM (${VM_SIZE:-existente})"
info "SQL: $SQL_SERVER | Storage: $ST_APP (aplicación) y $ST_EXT (tercero simulado)"
info "Siguiente paso: ./scripts/02-test.sh all"
