# Evidencia Técnica Consolidada — az305-lab02b

> Salidas sanitizadas automáticamente (sin GUIDs, correos ni direcciones IPv4).

<!-- BEGIN:01-jerarquia.txt -->
## Bloque: `01-jerarquia.txt`
- **Generado (UTC):** `2026-11-28T21:07:31Z`

```text
OK    | Política base de afwp-prod-child | esperado: afwp-corp-base | obtenido: afwp-corp-base
OK    | La padre lista a la hija | esperado: 1 | obtenido: 1
OK    | Política asociada al firewall | esperado: afwp-prod-child | obtenido: afwp-prod-child
OK    | Firewalls asociados directamente a la padre | esperado: 0 | obtenido: 0
OK    | SKU del firewall | esperado: Standard | obtenido: Standard
OK    | Threat Intelligence en la padre | esperado: Deny | obtenido: Deny
OK    | Threat Intelligence en la hija | esperado: Deny | obtenido: Deny
OK    | DNS proxy definido en la padre | esperado: true | obtenido: true

Grupos de reglas de afwp-corp-base
Grupo                 Prioridad    Colecciones
--------------------  -----------  -----------------------
rcg-corp-network      400          net-corp-allow-platform
rcg-corp-application  500          app-corp-deny

Grupos de reglas de afwp-prod-child
Grupo                 Prioridad    Colecciones
--------------------  -----------  ----------------
rcg-prod-dnat         100          nat-prod-inbound
rcg-prod-network      150          net-prod-allow
rcg-prod-application  200          app-prod-allow
```
<!-- END:01-jerarquia.txt -->

<!-- BEGIN:02-enrutamiento.txt -->
## Bloque: `02-enrutamiento.txt`
- **Generado (UTC):** `2026-11-28T21:08:37Z`

```text
OK    | Peerings del hub en estado Connected | esperado: 2 | obtenido: 2
OK    | Ruta predeterminada efectiva en nic-client | esperado: firewall | obtenido: firewall
OK    | Ruta predeterminada efectiva en nic-web | esperado: firewall | obtenido: firewall
OK    | Salida predeterminada deshabilitada en snet-client | esperado: false | obtenido: false
OK    | Salida predeterminada deshabilitada en snet-web | esperado: false | obtenido: false
OK    | IP públicas en vm-client | esperado: 0 | obtenido: 0
OK    | IP públicas en vm-web | esperado: 0 | obtenido: 0
OK    | Servidor DNS de vm-client | esperado: firewall | obtenido: firewall
```
<!-- END:02-enrutamiento.txt -->

<!-- BEGIN:03-salida-internet.txt -->
## Bloque: `03-salida-internet.txt`
- **Generado (UTC):** `2026-11-28T21:09:46Z`

```text
OK    | Cliente HTTPS www.google.com (permitido por la hija) [HTTP 200, curl 0] | esperado: PERMITIDO | obtenido: PERMITIDO
OK    | Cliente HTTPS www.wikipedia.org (la hija permite, la padre deniega) [HTTP 000, curl 35] | esperado: BLOQUEADO | obtenido: BLOQUEADO
OK    | Cliente HTTP  www.wikipedia.org (la hija permite, la padre deniega) [HTTP 470, curl 0] | esperado: BLOQUEADO | obtenido: BLOQUEADO
OK    | Cliente HTTPS www.kernel.org (sin regla) [HTTP 000, curl 35] | esperado: BLOQUEADO | obtenido: BLOQUEADO
OK    | Cliente HTTP  www.kernel.org (sin regla) [HTTP 470, curl 0] | esperado: BLOQUEADO | obtenido: BLOQUEADO
OK    | IP de salida vista desde Internet | esperado: IP pública del firewall | obtenido: IP pública del firewall
OK    | Web HTTPS www.google.com (la regla solo incluye la subred cliente) [HTTP 000, curl 35] | esperado: BLOQUEADO | obtenido: BLOQUEADO
```
<!-- END:03-salida-internet.txt -->

<!-- BEGIN:04-este-oeste.txt -->
## Bloque: `04-este-oeste.txt`
- **Generado (UTC):** `2026-11-28T21:10:53Z`

```text
OK    | Control: SSH (22) escuchando en la VM web | esperado: si | obtenido: si
OK    | Control: HTTP (80) escuchando en la VM web | esperado: si | obtenido: si
OK    | Cliente -> web TCP 80 (regla client-to-web-http) | esperado: PERMITIDO | obtenido: PERMITIDO
OK    | Cliente -> web TCP 22 (sin regla) | esperado: BLOQUEADO | obtenido: BLOQUEADO
```
<!-- END:04-este-oeste.txt -->

<!-- BEGIN:05-dnat.txt -->
## Bloque: `05-dnat.txt`
- **Generado (UTC):** `2026-11-28T21:11:47Z`

```text
OK    | Cloud Shell -> IP pública del firewall, puerto 80 | esperado: página de la VM web | obtenido: página de la VM web
OK    | Cloud Shell -> puerto 8080 (sin regla DNAT) | esperado: BLOQUEADO | obtenido: BLOQUEADO
OK    | Origen que ve el servidor web | esperado: AzureFirewallSubnet | obtenido: AzureFirewallSubnet
```
<!-- END:05-dnat.txt -->

<!-- BEGIN:06-threat-intel.txt -->
## Bloque: `06-threat-intel.txt`
- **Generado (UTC):** `2026-11-28T21:12:24Z`

```text
OK    | Control: existe la regla que permite el FQDN de prueba | esperado: 1 | obtenido: 1
OK    | Cliente HTTP al FQDN malicioso de prueba [HTTP 470, curl 0] | esperado: BLOQUEADO | obtenido: BLOQUEADO
```
<!-- END:06-threat-intel.txt -->

<!-- BEGIN:07-cambios-de-politica.txt -->
## Bloque: `07-cambios-de-politica.txt`
- **Generado (UTC):** `2026-11-28T21:28:55Z`

```text
OK    | Estado inicial de www.google.com | esperado: PERMITIDO | obtenido: PERMITIDO
OK    | Estado inicial de www.kernel.org | esperado: BLOQUEADO | obtenido: BLOQUEADO
OK    | Padre: agregar denegación corporativa -> www.google.com (comando aplicado en 197 s) | esperado: BLOQUEADO | obtenido: BLOQUEADO
OK    | Padre: retirar la denegación -> www.google.com (comando aplicado en 194 s) | esperado: PERMITIDO | obtenido: PERMITIDO
OK    | Hija: agregar permiso del entorno -> www.kernel.org (comando aplicado en 196 s) | esperado: PERMITIDO | obtenido: PERMITIDO
OK    | Hija: retirar el permiso -> www.kernel.org (comando aplicado en 194 s) | esperado: BLOQUEADO | obtenido: BLOQUEADO
OK    | La asociación firewall-política no se modificó | esperado: sin cambios | obtenido: sin cambios
```
<!-- END:07-cambios-de-politica.txt -->

<!-- BEGIN:08-logs.txt -->
## Bloque: `08-logs.txt`
- **Generado (UTC):** `2026-11-28T21:29:36Z`

```text
OK    | Denegación de la padre (www.wikipedia.org) | esperado: sí | obtenido: sí
OK    | Permiso de la hija (www.google.com) | esperado: sí | obtenido: sí
OK    | SSH entre spokes denegado | esperado: sí | obtenido: sí
OK    | Conexión DNAT registrada | esperado: sí | obtenido: sí
OK    | Threat Intelligence registrado | esperado: sí | obtenido: sí
OK    | Consultas del DNS proxy | esperado: sí | obtenido: sí

Consulta: queries/application-rules.kql
Action    Eventos    Fqdn               Policy           Rule                   RuleCollection    TableName
--------  ---------  -----------------  ---------------  ---------------------  ----------------  -------------
Allow     1          api.ipify.org      afwp-prod-child  allow-egress-ip-check  app-prod-allow    PrimaryResult
Allow     3          www.google.com     afwp-prod-child  allow-web              app-prod-allow    PrimaryResult
Deny      1          www.google.com     afwp-corp-base   temp-deny-corp         app-corp-deny     PrimaryResult
Deny      1          www.google.com                                                               PrimaryResult
Allow     1          www.kernel.org     afwp-prod-child  temp-allow-prod        app-prod-allow    PrimaryResult
Deny      4          www.kernel.org                                                               PrimaryResult
Deny      2          www.wikipedia.org  afwp-corp-base   deny-wikipedia         app-corp-deny     PrimaryResult

Consulta: queries/network-rules.kql
Action    DestinationPort    Eventos    Policy           Protocol    Rule                RuleCollection    TableName
--------  -----------------  ---------  ---------------  ----------  ------------------  ----------------  -------------
Deny      22                 7                           TCP                                               PrimaryResult
Deny      80                 2                           TCP                                               PrimaryResult
Allow     80                 1          afwp-prod-child  TCP         client-to-web-http  net-prod-allow    PrimaryResult

Consulta: queries/nat-rules.kql
DestinationPort    Eventos    Policy           Rule           RuleCollection    TableName      TranslatedPort
-----------------  ---------  ---------------  -------------  ----------------  -------------  ----------------
80                 1          afwp-prod-child  dnat-web-http  nat-prod-inbound  PrimaryResult  80

Consulta: queries/threat-intel.kql
Action    Eventos    Fqdn                                           TableName      ThreatDescription
--------  ---------  ---------------------------------------------  -------------  -------------------------------------------------------------------
Deny      1          testmaliciousdomain.eastus.cloudapp.azure.com  PrimaryResult  ThreatIntel: This is a test indicator for a Microsoft owned domain.
Deny      3                                                         PrimaryResult  Destination Reported by Threat Intelligence

Consulta: queries/dns-proxy.kql
Eventos    QueryName           QueryType    ResponseCode    TableName
---------  ------------------  -----------  --------------  -------------
8          www.google.com.     A            NOERROR         PrimaryResult
7          www.google.com.     AAAA         NOERROR         PrimaryResult
5          www.kernel.org.     A            NOERROR         PrimaryResult
1          www.kernel.org.     AAAA         NOERROR         PrimaryResult
1          www.wikipedia.org.  A            NOERROR         PrimaryResult
```
<!-- END:08-logs.txt -->
