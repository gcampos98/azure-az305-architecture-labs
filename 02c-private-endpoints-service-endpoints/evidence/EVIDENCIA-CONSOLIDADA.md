# Evidencia Técnica Consolidada — az305-lab02c

> Salidas sanitizadas automáticamente (sin GUIDs, correos ni direcciones IPv4).

<!-- BEGIN:01-baseline.txt -->
## Bloque: `01-baseline.txt`
- **Generado (UTC):** `2026-11-29T13:50:09Z`

```text
OK    | Línea base: acceso de red público de Azure SQL | esperado: Enabled | obtenido: Enabled
OK    | Línea base: acceso de red público de Storage | esperado: Enabled | obtenido: Enabled
OK    | Línea base: service endpoints en snet-app | esperado: 0 | obtenido: 0
OK    | Línea base: reglas de VNet en Azure SQL | esperado: 0 | obtenido: 0
OK    | Línea base: reglas de VNet en Storage | esperado: 0 | obtenido: 0
OK    | Línea base: acción por defecto del firewall de Storage | esperado: Deny | obtenido: Deny
OK    | Línea base: DNS de la cuenta de almacenamiento (desde la VM) | esperado: publica | obtenido: publica
OK    | Línea base: DNS del servidor SQL (desde la VM) | esperado: publica | obtenido: publica
OK    | Línea base: subir un blob a la cuenta de la aplicación | esperado: 403 AuthorizationFailure | obtenido: 403 AuthorizationFailure
OK    | Línea base: consulta a Azure SQL | esperado: FIREWALL | obtenido: FIREWALL
OK    | Línea base: subir un blob a la cuenta de un tercero | esperado: 201 | obtenido: 201
```
<!-- END:01-baseline.txt -->

<!-- BEGIN:02-service-endpoint.txt -->
## Bloque: `02-service-endpoint.txt`
- **Generado (UTC):** `2026-11-29T13:52:08Z`

```text
OK    | Service Endpoint: acceso de red público de Azure SQL | esperado: Enabled | obtenido: Enabled
OK    | Service Endpoint: acceso de red público de Storage | esperado: Enabled | obtenido: Enabled
OK    | Service Endpoint: service endpoints en snet-app | esperado: 2 | obtenido: 2
OK    | Service Endpoint: reglas de VNet en Azure SQL | esperado: 1 | obtenido: 1
OK    | Service Endpoint: reglas de VNet en Storage | esperado: 1 | obtenido: 1
OK    | Service Endpoint: DNS de la cuenta de almacenamiento (desde la VM) | esperado: publica | obtenido: publica
OK    | Service Endpoint: DNS del servidor SQL (desde la VM) | esperado: publica | obtenido: publica
OK    | Service Endpoint: subir un blob a la cuenta de la aplicación | esperado: 201 | obtenido: 201
OK    | Service Endpoint: consulta a Azure SQL | esperado: OK | obtenido: OK
OK    | Service Endpoint: subir un blob a la cuenta de un tercero | esperado: 201 | obtenido: 201
OK    | Service Endpoint: ruta VirtualNetworkServiceEndpoint en la NIC | esperado: si | obtenido: si
Dirección de origen que ve Azure SQL: privada
El nombre sigue resolviendo a una IP pública y la subred también alcanza cuentas de terceros.
```
<!-- END:02-service-endpoint.txt -->

<!-- BEGIN:03-private-endpoint.txt -->
## Bloque: `03-private-endpoint.txt`
- **Generado (UTC):** `2026-11-29T15:00:19Z`

```text
OK    | Conexión privada de Storage | esperado: Approved | obtenido: Approved
OK    | Conexión privada de Azure SQL | esperado: Approved | obtenido: Approved
OK    | Convivencia: acceso de red público de Azure SQL | esperado: Enabled | obtenido: Enabled
OK    | Convivencia: acceso de red público de Storage | esperado: Enabled | obtenido: Enabled
OK    | Convivencia: service endpoints en snet-app | esperado: 2 | obtenido: 2
OK    | Convivencia: reglas de VNet en Azure SQL | esperado: 1 | obtenido: 1
OK    | Convivencia: reglas de VNet en Storage | esperado: 1 | obtenido: 1
OK    | Convivencia: DNS de la cuenta de almacenamiento (desde la VM) | esperado: privada | obtenido: privada
OK    | Convivencia: DNS del servidor SQL (desde la VM) | esperado: privada | obtenido: privada
OK    | Convivencia: subir un blob a la cuenta de la aplicación | esperado: 201 | obtenido: 201
OK    | Convivencia: consulta a Azure SQL | esperado: OK | obtenido: OK
OK    | Convivencia: subir un blob a la cuenta de un tercero | esperado: 201 | obtenido: 201
OK    | Acceso público cerrado: acceso de red público de Azure SQL | esperado: Disabled | obtenido: Disabled
OK    | Acceso público cerrado: acceso de red público de Storage | esperado: Disabled | obtenido: Disabled
OK    | Acceso público cerrado: service endpoints en snet-app | esperado: 0 | obtenido: 0
OK    | Acceso público cerrado: reglas de VNet en Azure SQL | esperado: 0 | obtenido: 0
OK    | Acceso público cerrado: reglas de VNet en Storage | esperado: 0 | obtenido: 0
OK    | Acceso público cerrado: DNS de la cuenta de almacenamiento (desde la VM) | esperado: privada | obtenido: privada
OK    | Acceso público cerrado: DNS del servidor SQL (desde la VM) | esperado: privada | obtenido: privada
OK    | Acceso público cerrado: subir un blob a la cuenta de la aplicación | esperado: 201 | obtenido: 201
OK    | Acceso público cerrado: consulta a Azure SQL | esperado: OK | obtenido: OK
OK    | Acceso público cerrado: subir un blob a la cuenta de un tercero | esperado: 201 | obtenido: 201
OK    | Ruta InterfaceEndpoint en la NIC | esperado: si | obtenido: si
Dirección de origen que ve Azure SQL: privada
OK    | Desde Cloud Shell, DNS de la cuenta de almacenamiento | esperado: publica | obtenido: publica
OK    | Desde Cloud Shell, DNS del servidor SQL | esperado: publica | obtenido: publica
OK    | Desde Cloud Shell, conexión a Azure SQL | esperado: rechazado: acceso público deshabilitado | obtenido: rechazado: acceso público deshabilitado
```
<!-- END:03-private-endpoint.txt -->

<!-- BEGIN:04-exfiltracion.txt -->
## Bloque: `04-exfiltracion.txt`
- **Generado (UTC):** `2026-11-29T15:06:00Z`

```text
OK    | Solo con Private Endpoint: DNS de la cuenta de almacenamiento (desde la VM) | esperado: privada | obtenido: privada
OK    | Solo con Private Endpoint: DNS del servidor SQL (desde la VM) | esperado: privada | obtenido: privada
OK    | Solo con Private Endpoint: subir un blob a la cuenta de la aplicación | esperado: 201 | obtenido: 201
OK    | Solo con Private Endpoint: consulta a Azure SQL | esperado: OK | obtenido: OK
OK    | Solo con Private Endpoint: subir un blob a la cuenta de un tercero | esperado: 201 | obtenido: 201
OK    | Con la regla: la VM observó el bloqueo | esperado: bloqueo observado | obtenido: bloqueo observado
OK    | Con la regla: subir un blob a la cuenta de un tercero (000 = sin conexión) | esperado: 000 | obtenido: 000
OK    | Con la regla: subir un blob por Private Endpoint | esperado: 201 | obtenido: 201
OK    | Con la regla: consulta a Azure SQL por Private Endpoint | esperado: OK | obtenido: OK
OK    | Regla retirada: DNS de la cuenta de almacenamiento (desde la VM) | esperado: privada | obtenido: privada
OK    | Regla retirada: DNS del servidor SQL (desde la VM) | esperado: privada | obtenido: privada
OK    | Regla retirada: subir un blob a la cuenta de la aplicación | esperado: 201 | obtenido: 201
OK    | Regla retirada: consulta a Azure SQL | esperado: OK | obtenido: OK
OK    | Regla retirada: subir un blob a la cuenta de un tercero | esperado: 201 | obtenido: 201
```
<!-- END:04-exfiltracion.txt -->
