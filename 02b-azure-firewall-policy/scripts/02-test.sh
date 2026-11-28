#!/usr/bin/env bash
# Pruebas del Laboratorio 02B. Uso: ./scripts/02-test.sh <subcomando>
# shellcheck source=00-common.sh
source "$(dirname "${BASH_SOURCE[0]}")/00-common.sh"

: "${PROBE_TRIES:=6}"
: "${PROBE_WAIT:=15}"
: "${LOG_POLLS:=20}"
: "${LOG_WAIT:=60}"

usage() {
  cat <<'MSG'
Uso: ./scripts/02-test.sh <subcomando>
  hierarchy      Herencia entre políticas y asociación al firewall
  routing        Rutas efectivas, DNS proxy y VM sin IP pública
  egress         Salida a Internet: permitido, denegado por la padre y por defecto
  eastwest       Tráfico entre spokes: HTTP permitido, SSH denegado
  dnat           Publicación de la web interna mediante DNAT
  threatintel    Threat Intelligence bloquea aunque exista una regla que permite
  policy-change  Un cambio en la padre y otro en la hija se aplican sin tocar el firewall
  logs           Evidencia en Log Analytics (puede esperar la ingesta)
  all            Todas las anteriores, en ese orden
MSG
}

# --- Comprobaciones ------------------------------------------------------------
REPORT=""
FAILED=0

start_test() {
  log "$1"
  REPORT=""
  FAILED=0
}

note() { REPORT+="$*"$'\n'; }

# check <descripción> <esperado> <obtenido>
check() {
  local mark="OK   "
  if [[ "$2" != "$3" ]]; then
    mark="FALLA"
    FAILED=$((FAILED + 1))
  fi
  note "$mark | $1 | esperado: $2 | obtenido: $3"
}

print_report() { printf '%s' "$REPORT"; }

# finish_test <bloque>: solo guarda evidencia si todo salió como se esperaba
finish_test() {
  if ((FAILED > 0)); then
    print_report
    die "$FAILED comprobación(es) fallaron en $1. No se guardó evidencia de este bloque."
  fi
  save_evidence "$1" print_report
}

# --- Sondas HTTP ejecutadas dentro de las VM (sintaxis POSIX) ------------------
# Salida: RESULT|id|dns|código HTTP|código de curl|mensaje de bloqueo del firewall
PROBE_FN='probe() {
  id="$1"; host="$2"; shift 2
  if getent ahostsv4 "$host" >/dev/null 2>&1; then dns=ok; else dns=fail; fi
  body="$(mktemp)"
  code="$(curl -4 -sS -m 20 -o "$body" -w "%{http_code}" "$@" 2>/dev/null)"; rc=$?
  deny=no; if grep -q "Action: Deny" "$body"; then deny=yes; fi
  rm -f "$body"
  echo "RESULT|$id|$dns|$code|$rc|$deny"
}'

# probe_call <id> <http|https> <fqdn>
probe_call() { printf 'probe %s %s %s://%s/\n' "$1" "$3" "$2" "$3"; }

result_line() { # salida id
  local line
  line="$(grep "^RESULT|$2|" <<<"$1" | tail -n 1 || true)"
  [[ -n "$line" ]] || die "La VM no devolvió el resultado '$2'. Salida: $1"
  printf '%s' "$line"
}

# verdict <http|https> <línea RESULT>: PERMITIDO, BLOQUEADO o INDETERMINADO
verdict() {
  local dns code rc deny
  IFS='|' read -r _ _ dns code rc deny <<<"$2"
  if [[ "$rc" == "0" && "$code" =~ ^[23] && "$deny" == "no" ]]; then
    echo PERMITIDO
  elif [[ "$deny" == "yes" || "$code" == "470" ]]; then
    echo BLOQUEADO
  elif [[ "$1" == "https" && "$dns" == "ok" && "$rc" =~ ^(35|52|56)$ ]]; then
    # En HTTPS el firewall corta la conexión TLS: no hay respuesta HTTP que leer
    echo BLOQUEADO
  else
    echo INDETERMINADO
  fi
}

describe_probe() { # línea RESULT
  local code rc
  IFS='|' read -r _ _ _ code rc _ <<<"$1"
  printf 'HTTP %s, curl %s' "$code" "$rc"
}

# check_probe <descripción> <esperado> <http|https> <salida> <id>
check_probe() {
  local line
  line="$(result_line "$4" "$5")"
  check "$1 [$(describe_probe "$line")]" "$2" "$(verdict "$3" "$line")"
}

# --- 1. Jerarquía de políticas -------------------------------------------------
test_hierarchy() {
  start_test "Jerarquía de políticas"
  local base assoc children
  base="$(policy_prop "$POL_CHILD" basePolicy.id)"
  assoc="$(fw_prop firewallPolicy.id)"
  children="$(policy_prop "$POL_PARENT" "length((childPolicies || \`[]\`)[?ends_with(id, '/$POL_CHILD')])")"
  check "Política base de $POL_CHILD" "$POL_PARENT" "${base##*/}"
  check "La padre lista a la hija" "1" "$children"
  check "Política asociada al firewall" "$POL_CHILD" "${assoc##*/}"
  check "Firewalls asociados directamente a la padre" "0" \
    "$(policy_prop "$POL_PARENT" "length(firewalls || \`[]\`)")"
  check "SKU del firewall" "Standard" "$(fw_prop sku.tier)"
  check "Threat Intelligence en la padre" "Deny" "$(policy_prop "$POL_PARENT" threatIntelMode)"
  check "Threat Intelligence en la hija" "Deny" "$(policy_prop "$POL_CHILD" threatIntelMode)"
  check "DNS proxy definido en la padre" "true" \
    "$(policy_prop "$POL_PARENT" dnsSettings.enableProxy | tr '[:upper:]' '[:lower:]')"
  local policy
  for policy in "$POL_PARENT" "$POL_CHILD"; do
    note ""
    note "Grupos de reglas de $policy"
    note "$(az network firewall policy rule-collection-group list -g "$RG" --policy-name "$policy" \
      --query "sort_by([], &priority)[].{Grupo:name, Prioridad:priority, Colecciones:join(', ', ruleCollections[].name)}" \
      -o table)"
  done
  finish_test 01-jerarquia.txt
}

# --- 2. Enrutamiento -----------------------------------------------------------
effective_default_route() { # nic
  az network nic show-effective-route-table -g "$RG" -n "$1" \
    --query "value[?state=='Active' && addressPrefix[0]=='0.0.0.0/0'] | [0].join(' ', [nextHopType, nextHopIpAddress[0]])" \
    -o tsv
}

test_routing() {
  start_test "Enrutamiento forzado, DNS proxy y exposición de las VM"
  local fw_ip nic vm subnet vnet route dns
  fw_ip="$(fw_private_ip)"
  check "Peerings del hub en estado Connected" "2" \
    "$(az network vnet peering list -g "$RG" --vnet-name vnet-hub \
      --query "length([?peeringState=='Connected'])" -o tsv)"
  for nic in "$NIC_CLIENT" "$NIC_WEB"; do
    route="$(effective_default_route "$nic")" || route="sin ruta efectiva"
    if [[ "$route" == "VirtualAppliance $fw_ip" ]]; then route="firewall"; fi
    check "Ruta predeterminada efectiva en $nic" "firewall" "$route"
  done
  for pair in "vnet-spoke-client snet-client" "vnet-spoke-web snet-web"; do
    read -r vnet subnet <<<"$pair"
    check "Salida predeterminada deshabilitada en $subnet" "false" \
      "$(az network vnet subnet show -g "$RG" --vnet-name "$vnet" -n "$subnet" \
        --query defaultOutboundAccess -o tsv | tr '[:upper:]' '[:lower:]')"
  done
  for vm in "$VM_CLIENT" "$VM_WEB"; do
    check "IP públicas en $vm" "0" \
      "$(az vm list-ip-addresses -g "$RG" -n "$vm" \
        --query "length([0].virtualMachine.network.publicIpAddresses || \`[]\`)" -o tsv)"
  done
  dns="$(run_in_vm "$VM_CLIENT" \
    "awk '/^nameserver/ {print \"DNS|\" \$2; exit}' /run/systemd/resolve/resolv.conf")"
  dns="$(sed -n 's/^DNS|//p' <<<"$dns")"
  if [[ "$dns" == "$fw_ip" ]]; then dns="firewall"; fi
  check "Servidor DNS de $VM_CLIENT" "firewall" "$dns"
  finish_test 02-enrutamiento.txt
}

# --- 3. Salida a Internet ------------------------------------------------------
test_egress() {
  start_test "Salida a Internet controlada por reglas de aplicación"
  local script out web_out egress public_ip
  script="$PROBE_FN
$(probe_call allow https "$FQDN_ALLOWED")
$(probe_call parent-https https "$FQDN_PARENT_DENY")
$(probe_call parent-http http "$FQDN_PARENT_DENY")
$(probe_call default-https https "$FQDN_DEFAULT_DENY")
$(probe_call default-http http "$FQDN_DEFAULT_DENY")
echo \"EGRESSIP|\$(curl -4 -sS -m 20 https://$FQDN_EGRESS_IP)\""
  out="$(run_in_vm "$VM_CLIENT" "$script")"
  check_probe "Cliente HTTPS $FQDN_ALLOWED (permitido por la hija)" PERMITIDO https "$out" allow
  check_probe "Cliente HTTPS $FQDN_PARENT_DENY (la hija permite, la padre deniega)" \
    BLOQUEADO https "$out" parent-https
  check_probe "Cliente HTTP  $FQDN_PARENT_DENY (la hija permite, la padre deniega)" \
    BLOQUEADO http "$out" parent-http
  check_probe "Cliente HTTPS $FQDN_DEFAULT_DENY (sin regla)" BLOQUEADO https "$out" default-https
  check_probe "Cliente HTTP  $FQDN_DEFAULT_DENY (sin regla)" BLOQUEADO http "$out" default-http
  public_ip="$(fw_public_ip)"
  egress="$(sed -n 's/^EGRESSIP|//p' <<<"$out")"
  if [[ "$egress" == "$public_ip" ]]; then egress="IP pública del firewall"; fi
  check "IP de salida vista desde Internet" "IP pública del firewall" "$egress"

  web_out="$(run_in_vm "$VM_WEB" "$PROBE_FN
$(probe_call web-egress https "$FQDN_ALLOWED")")"
  check_probe "Web HTTPS $FQDN_ALLOWED (la regla solo incluye la subred cliente)" \
    BLOQUEADO https "$web_out" web-egress
  finish_test 03-salida-internet.txt
}

# --- 4. Este-oeste -------------------------------------------------------------
test_eastwest() {
  start_test "Tráfico entre spokes controlado por reglas de red"
  local out listen
  listen="$(run_in_vm "$VM_WEB" 'for p in 22 80; do
  if ss -ltnH | awk "{print \$4}" | grep -q ":$p\$"; then echo "LISTEN|$p|si"; else echo "LISTEN|$p|no"; fi
done')"
  check "Control: SSH (22) escuchando en la VM web" "si" "$(sed -n 's/^LISTEN|22|//p' <<<"$listen")"
  check "Control: HTTP (80) escuchando en la VM web" "si" "$(sed -n 's/^LISTEN|80|//p' <<<"$listen")"
  out="$(run_in_vm "$VM_CLIENT" "if curl -4 -sS -m 15 http://$WEB_IP/ | grep -q '$WEB_MARKER'; then echo 'HTTP80|PERMITIDO'; else echo 'HTTP80|BLOQUEADO'; fi
if timeout 10 bash -c 'exec 3<>/dev/tcp/$WEB_IP/22' 2>/dev/null; then echo 'SSH22|PERMITIDO'; else echo 'SSH22|BLOQUEADO'; fi")"
  check "Cliente -> web TCP 80 (regla client-to-web-http)" PERMITIDO \
    "$(sed -n 's/^HTTP80|//p' <<<"$out")"
  check "Cliente -> web TCP 22 (sin regla)" BLOQUEADO "$(sed -n 's/^SSH22|//p' <<<"$out")"
  finish_test 04-este-oeste.txt
}

# --- 5. DNAT -------------------------------------------------------------------
test_dnat() {
  start_test "DNAT: publicar la web interna a través del firewall"
  local source_ip public_ip nonce body result="sin respuesta" other="BLOQUEADO" seen i
  source_ip="$(my_source_ip)"
  retry 6 20 ensure_dnat_rule "$source_ip"
  public_ip="$(fw_public_ip)"
  nonce="probe-$(new_suffix)"
  for ((i = 1; i <= PROBE_TRIES; i++)); do
    body="$(curl -4 -sS -m 10 "http://$public_ip/?$nonce" 2>/dev/null || true)"
    if grep -q "$WEB_MARKER" <<<"$body"; then
      result="página de la VM web"
      break
    fi
    info "Esperando respuesta por DNAT ($i/$PROBE_TRIES)"
    sleep "$PROBE_WAIT"
  done
  if [[ "$result" != "página de la VM web" ]]; then
    warn "Si tu IP de salida difiere de la detectada, exporta MY_IP (por ejemplo, un rango /24) y repite."
  fi
  check "Cloud Shell -> IP pública del firewall, puerto 80" "página de la VM web" "$result"
  if curl -4 -sS -m 10 -o /dev/null "http://$public_ip:8080/" 2>/dev/null; then other="PERMITIDO"; fi
  check "Cloud Shell -> puerto 8080 (sin regla DNAT)" BLOQUEADO "$other"
  seen="$(run_in_vm "$VM_WEB" "journalctl -u az305-web --no-pager | grep -F '$nonce' | tail -n 1 |
grep -oE '([0-9]{1,3}\\.){3}[0-9]{1,3}' | head -n 1 | sed 's/^/SOURCE|/'")"
  seen="$(sed -n 's/^SOURCE|//p' <<<"$seen")"
  # El firewall aplica SNAT al tráfico DNAT: la web ve una IP de AzureFirewallSubnet
  if [[ "$seen" == "${FW_SUBNET_PREFIX%.*}."* ]]; then seen="AzureFirewallSubnet"; fi
  check "Origen que ve el servidor web" "AzureFirewallSubnet" "$seen"
  finish_test 05-dnat.txt
}

# --- 6. Threat Intelligence ----------------------------------------------------
test_threatintel() {
  start_test "Threat Intelligence en modo Deny"
  local out
  check "Control: existe la regla que permite el FQDN de prueba" "1" \
    "$(rule_count "$POL_CHILD" "$RCG_PROD_APP" "$COL_PROD_APP" allow-threat-intel-test)"
  # --resolve usa una IP ficticia: el FQDN de prueba no necesita resolver en el cliente
  out="$(run_in_vm "$VM_CLIENT" "$PROBE_FN
probe threat $FQDN_THREAT --resolve $FQDN_THREAT:80:1.2.3.4 http://$FQDN_THREAT/")"
  check_probe "Cliente HTTP al FQDN malicioso de prueba" BLOQUEADO http "$out" threat
  finish_test 06-threat-intel.txt
}

# --- 7. Cambios de política ----------------------------------------------------
TEMP_PARENT_RULE="temp-deny-corp"
TEMP_CHILD_RULE="temp-allow-prod"

remove_temp_rules() {
  retry 6 20 remove_rule "$POL_PARENT" "$RCG_CORP_APP" "$COL_CORP_DENY" "$TEMP_PARENT_RULE"
  retry 6 20 remove_rule "$POL_CHILD" "$RCG_PROD_APP" "$COL_PROD_APP" "$TEMP_CHILD_RULE"
}

# wait_verdict <fqdn> <esperado>: sondea desde el cliente hasta obtener el resultado esperado
wait_verdict() {
  local out result="INDETERMINADO" i
  for ((i = 1; i <= PROBE_TRIES; i++)); do
    out="$(run_in_vm "$VM_CLIENT" "$PROBE_FN
$(probe_call change https "$1")")"
    result="$(verdict https "$(result_line "$out" change)")"
    [[ "$result" != "$2" ]] || break
    info "Aún $result, se esperaba $2 ($i/$PROBE_TRIES)" >&2
    sleep "$PROBE_WAIT"
  done
  echo "$result"
}

# change_step <descripción> <fqdn> <esperado> <comando...>
change_step() {
  local desc="$1" fqdn="$2" expected="$3" start elapsed result
  shift 3
  info "$desc"
  start=$SECONDS
  retry 6 20 "$@"
  elapsed=$((SECONDS - start))
  result="$(wait_verdict "$fqdn" "$expected")"
  check "$desc -> $fqdn (comando aplicado en ${elapsed} s)" "$expected" "$result"
}

test_policy_change() {
  start_test "Gobierno centralizado: cambios en la política"
  local assoc_before assoc_after
  remove_temp_rules
  assoc_before="$(fw_prop firewallPolicy.id)"
  trap 'remove_temp_rules || warn "Quedaron reglas temporales: repite policy-change."' EXIT
  check "Estado inicial de $FQDN_ALLOWED" PERMITIDO "$(wait_verdict "$FQDN_ALLOWED" PERMITIDO)"
  check "Estado inicial de $FQDN_DEFAULT_DENY" BLOQUEADO \
    "$(wait_verdict "$FQDN_DEFAULT_DENY" BLOQUEADO)"

  change_step "Padre: agregar denegación corporativa" "$FQDN_ALLOWED" BLOQUEADO \
    ensure_filter_rule "$POL_PARENT" "$RCG_CORP_APP" "$COL_CORP_DENY" 100 Deny \
    "$TEMP_PARENT_RULE" ApplicationRule --source-addresses "$CLIENT_SUBNET_PREFIX" \
    --protocols Http=80 Https=443 --target-fqdns "$FQDN_ALLOWED"
  change_step "Padre: retirar la denegación" "$FQDN_ALLOWED" PERMITIDO \
    remove_rule "$POL_PARENT" "$RCG_CORP_APP" "$COL_CORP_DENY" "$TEMP_PARENT_RULE"

  change_step "Hija: agregar permiso del entorno" "$FQDN_DEFAULT_DENY" PERMITIDO \
    ensure_filter_rule "$POL_CHILD" "$RCG_PROD_APP" "$COL_PROD_APP" 100 Allow \
    "$TEMP_CHILD_RULE" ApplicationRule --source-addresses "$CLIENT_SUBNET_PREFIX" \
    --protocols Http=80 Https=443 --target-fqdns "$FQDN_DEFAULT_DENY"
  change_step "Hija: retirar el permiso" "$FQDN_DEFAULT_DENY" BLOQUEADO \
    remove_rule "$POL_CHILD" "$RCG_PROD_APP" "$COL_PROD_APP" "$TEMP_CHILD_RULE"

  trap - EXIT
  assoc_after="$(fw_prop firewallPolicy.id)"
  check "La asociación firewall-política no se modificó" "sin cambios" \
    "$([[ "$assoc_before" == "$assoc_after" ]] && echo "sin cambios" || echo "cambió")"
  finish_test 07-cambios-de-politica.txt
}

# --- 8. Logs -------------------------------------------------------------------
WORKSPACE_ID=""

law_query() { # KQL [argumentos de salida]
  local kql="$1"
  shift
  az monitor log-analytics query -w "$WORKSPACE_ID" --analytics-query "$kql" "$@"
}

# Número de filas que cumplen el filtro (0 si la tabla todavía no tiene datos)
law_count() {
  local n
  n="$(law_query "$1 | where TimeGenerated > ago(6h) | count" \
    --query "[0].Count" -o tsv 2>/dev/null)" || n=0
  echo "${n:-0}"
}

LOG_CHECKS=(
  "Denegación de la padre ($FQDN_PARENT_DENY)|AZFWApplicationRule | where Fqdn =~ '$FQDN_PARENT_DENY' and Action =~ 'Deny'"
  "Permiso de la hija ($FQDN_ALLOWED)|AZFWApplicationRule | where Fqdn =~ '$FQDN_ALLOWED' and Action =~ 'Allow'"
  "SSH entre spokes denegado|AZFWNetworkRule | where DestinationPort == 22 and Action =~ 'Deny'"
  "Conexión DNAT registrada|AZFWNatRule | where TranslatedPort == 80"
  "Threat Intelligence registrado|AZFWThreatIntel | where Fqdn contains 'testmaliciousdomain'"
  "Consultas del DNS proxy|AZFWDnsQuery | where QueryName contains 'google'"
)

all_logs_present() {
  local entry
  for entry in "${LOG_CHECKS[@]}"; do
    [[ "$(law_count "${entry#*|}")" != "0" ]] || return 1
  done
}

test_logs() {
  start_test "Evidencia en Log Analytics"
  require_extension log-analytics
  local entry found file
  WORKSPACE_ID="$(az monitor log-analytics workspace show -g "$RG" -n "$LAW_NAME" \
    --query customerId -o tsv)"
  wait_until "llegada de los logs (la primera vez puede tardar varios minutos)" \
    "$LOG_POLLS" "$LOG_WAIT" all_logs_present ||
    warn "No llegaron todos los registros esperados. Ejecuta antes las pruebas y repite: $0 logs"
  for entry in "${LOG_CHECKS[@]}"; do
    found="no"
    [[ "$(law_count "${entry#*|}")" == "0" ]] || found="sí"
    check "${entry%%|*}" "sí" "$found"
  done
  for file in application-rules network-rules nat-rules threat-intel dns-proxy; do
    note ""
    note "Consulta: queries/$file.kql"
    note "$(law_query "$(cat "$LAB_DIR/queries/$file.kql")" -o table)"
  done
  finish_test 08-logs.txt
}

run_test() {
  case "$1" in
    hierarchy) test_hierarchy ;;
    routing) test_routing ;;
    egress) test_egress ;;
    eastwest) test_eastwest ;;
    dnat) test_dnat ;;
    threatintel) test_threatintel ;;
    policy-change) test_policy_change ;;
    logs) test_logs ;;
  esac
}

ALL_TESTS=(hierarchy routing egress eastwest dnat threatintel policy-change logs)

CMD="${1:-}"
case "$CMD" in
  hierarchy | routing | egress | eastwest | dnat | threatintel | policy-change | logs | all) ;;
  *) usage; exit 1 ;;
esac

require_login
require_extension azure-firewall
require_deployment

if [[ "$CMD" == "all" ]]; then
  for t in "${ALL_TESTS[@]}"; do run_test "$t"; done
else
  run_test "$CMD"
fi
