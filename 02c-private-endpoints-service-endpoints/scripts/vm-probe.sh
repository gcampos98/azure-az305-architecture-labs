#!/bin/sh
# az305-probe: pruebas de red desde la VM con su identidad administrada (sin claves).
# El despliegue copia este archivo en /usr/local/bin/az305-probe.
set -u

SQLCMD=/opt/mssql-tools18/bin/sqlcmd
RESULT=/var/tmp/az305-exfil.result
SQL_RESOURCE="https%3A%2F%2Fdatabase.windows.net%2F"
STORAGE_RESOURCE="https%3A%2F%2Fstorage.azure.com%2F"

# token <recurso codificado>: token de la identidad administrada (servicio de metadatos)
token() {
  curl -sS -m 20 -H Metadata:true \
    "http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=$1" |
    python3 -c 'import sys,json; print(json.load(sys.stdin)["access_token"], end="")'
}

ip_class() {
  case "$1" in
    10.*) echo "privada" ;;
    "") echo "sin respuesta" ;;
    *) echo "publica" ;;
  esac
}

probe_dns() { # nombre
  ip=$(getent ahostsv4 "$1" | awk '{print $1; exit}')
  echo "DNS|$1|$(ip_class "$ip")"
}

probe_blob() { # cuenta
  bearer=$(token "$STORAGE_RESOURCE")
  headers=$(mktemp)
  code=$(printf 'dato de prueba' | curl -sS -o /dev/null -D "$headers" -w '%{http_code}' \
    --connect-timeout 8 -m 20 -X PUT -H "Authorization: Bearer $bearer" \
    -H "x-ms-version: 2021-08-06" -H "x-ms-blob-type: BlockBlob" --data-binary @- \
    "https://$1.blob.core.windows.net/datos/prueba-$(hostname).txt" 2>/dev/null)
  error=$(sed -n 's/^x-ms-error-code: *\([A-Za-z]*\).*/\1/Ip' "$headers" | head -n 1)
  rm -f "$headers"
  echo "BLOB|$1|${code:-000}|$error"
}

probe_sql() { # servidor
  file=$(mktemp)
  token "$SQL_RESOURCE" | iconv -f ascii -t UTF-16LE >"$file"
  out=$("$SQLCMD" -S "tcp:$1.database.windows.net,1433" -d labdb -G -P "$file" -l 30 -t 30 -b \
    -h -1 -W -s ',' -Q "SET NOCOUNT ON; INSERT dbo.lab_probe DEFAULT VALUES;
SELECT 'FILA', CAST(CONNECTIONPROPERTY('client_net_address') AS varchar(48));" 2>&1)
  rc=$?
  rm -f "$file"
  if [ "$rc" -eq 0 ] && echo "$out" | grep -q '^FILA,'; then
    client=$(echo "$out" | sed -n 's/^FILA,//p' | head -n 1)
    echo "SQL|OK|$(ip_class "$client")"
  elif echo "$out" | grep -qi 'not allowed to access the server'; then
    echo "SQL|FIREWALL|"
  elif echo "$out" | grep -qiE 'public network (access|interface)'; then
    echo "SQL|PUBLICO_DESHABILITADO|"
  else
    echo "SQL|ERROR|"
    echo "$out" | head -c 500 >&2
  fi
}

# Espera a que la cuenta externa deje de responder dos veces seguidas y,
# en ese momento, comprueba los destinos privados. Se ejecuta en segundo plano.
probe_exfil() { # cuenta-externa cuenta-app servidor-sql
  blocked=0
  tries=0
  external=""
  while [ "$tries" -lt 60 ]; do
    external=$(probe_blob "$1")
    case "$external" in
      *"|000|"*) blocked=$((blocked + 1)) ;;
      *) blocked=0 ;;
    esac
    if [ "$blocked" -ge 2 ]; then
      {
        echo "$external"
        probe_blob "$2"
        probe_sql "$3"
        echo "FIN|bloqueo observado"
      } >"$RESULT.tmp"
      mv "$RESULT.tmp" "$RESULT"
      return 0
    fi
    tries=$((tries + 1))
    sleep 5
  done
  { echo "$external"; echo "FIN|sin bloqueo"; } >"$RESULT.tmp"
  mv "$RESULT.tmp" "$RESULT"
}

case "${1:-}" in
  dns) probe_dns "$2" ;;
  blob) probe_blob "$2" ;;
  sql) probe_sql "$2" ;;
  appid)
    token "$SQL_RESOURCE" | python3 -c 'import sys,json,base64
payload = sys.stdin.read().split(".")[1]
data = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
print("APPID|" + data["appid"])'
    ;;
  exfil) probe_exfil "$2" "$3" "$4" ;;
  exfil-start)
    systemctl stop az305-exfil >/dev/null 2>&1
    systemctl reset-failed az305-exfil >/dev/null 2>&1
    rm -f "$RESULT"
    systemd-run --unit=az305-exfil --collect --quiet --setenv=HOME=/root \
      "$0" exfil "$2" "$3" "$4" && echo "INICIADO|si"
    ;;
  exfil-result) cat "$RESULT" 2>/dev/null || echo "FIN|pendiente" ;;
  *) echo "Uso: $0 dns|blob|sql|appid|exfil-start|exfil-result" >&2; exit 2 ;;
esac
