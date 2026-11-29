# Evidencia Técnica Consolidada — az305-lab02a

> Salidas sanitizadas automáticamente (sin GUIDs, correos ni direcciones IPv4).

<!-- BEGIN:01-peering.txt -->
## Bloque: `01-peering.txt`
- **Generado (UTC):** `2026-11-29T00:41:30Z`

```text
OK    | Las VNets están en regiones distintas | esperado: si | obtenido: si
Regiones: hub eastus, spoke westus2
OK    | Peering hub-to-spoke | esperado: Connected | obtenido: Connected
OK    | Peering spoke-to-hub | esperado: Connected | obtenido: Connected
OK    | IP públicas en vm-hub | esperado: 0 | obtenido: 0
OK    | IP públicas en vm-spoke | esperado: 0 | obtenido: 0
OK    | Valor de defaultOutboundAccess en snet-hub (false = subred privada) | esperado: false | obtenido: false
OK    | Valor de defaultOutboundAccess en snet-spoke (false = subred privada) | esperado: false | obtenido: false
OK    | Ruta efectiva del hub hacia el spoke | esperado: peering | obtenido: peering
OK    | Ruta efectiva del spoke hacia el hub | esperado: peering | obtenido: peering
Tipo de ruta efectiva: VNetGlobalPeering
OK    | Control: SSH (22) escuchando en vm-spoke | esperado: si | obtenido: si
OK    | Control: HTTP (80) escuchando en vm-spoke | esperado: si | obtenido: si
OK    | Sin bloqueos: HTTP 80 desde el hub | esperado: PERMITIDO | obtenido: PERMITIDO
OK    | Sin bloqueos: SSH 22 desde el hub | esperado: PERMITIDO | obtenido: PERMITIDO
OK    | Respuesta a ping entre regiones | esperado: si | obtenido: si
Latencia hub -> spoke (min/media/max/desv): 58.746/58.838/58.914/0.045 ms
```
<!-- END:01-peering.txt -->

<!-- BEGIN:02-nsg.txt -->
## Bloque: `02-nsg.txt`
- **Generado (UTC):** `2026-11-29T00:44:35Z`

```text
OK    | Antes del bloqueo: HTTP 80 desde el hub | esperado: PERMITIDO | obtenido: PERMITIDO
OK    | Antes del bloqueo: SSH 22 desde el hub | esperado: PERMITIDO | obtenido: PERMITIDO
OK    | Antes, entrada en vm-spoke: acceso | esperado: Allow | obtenido: Allow
OK    | Antes, entrada en vm-spoke: regla que decide | esperado: AllowVnetInBound | obtenido: AllowVnetInBound
OK    | Con la regla: HTTP 80 desde el hub | esperado: BLOQUEADO | obtenido: BLOQUEADO
OK    | Con la regla: SSH 22 desde el hub | esperado: PERMITIDO | obtenido: PERMITIDO
OK    | Con la regla, entrada en vm-spoke: acceso | esperado: Deny | obtenido: Deny
OK    | Con la regla, entrada en vm-spoke: regla que decide | esperado: deny-http-from-hub | obtenido: deny-http-from-hub
OK    | Con la regla, salida de vm-hub: acceso | esperado: Allow | obtenido: Allow
OK    | Con la regla, salida de vm-hub: regla que decide | esperado: AllowVnetOutBound | obtenido: AllowVnetOutBound
OK    | Con la regla, Next Hop no cambia | esperado: red privada de Azure | obtenido: red privada de Azure
OK    | La regla aparece entre las reglas efectivas de nic-spoke | esperado: si | obtenido: si
OK    | Regla retirada: HTTP 80 desde el hub | esperado: PERMITIDO | obtenido: PERMITIDO
OK    | Regla retirada: SSH 22 desde el hub | esperado: PERMITIDO | obtenido: PERMITIDO
OK    | Regla retirada, entrada en vm-spoke: acceso | esperado: Allow | obtenido: Allow
OK    | Regla retirada, entrada en vm-spoke: regla que decide | esperado: AllowVnetInBound | obtenido: AllowVnetInBound
```
<!-- END:02-nsg.txt -->

<!-- BEGIN:03-udr.txt -->
## Bloque: `03-udr.txt`
- **Generado (UTC):** `2026-11-29T01:10:02Z`

```text
OK    | Antes, siguiente salto | esperado: red privada de Azure | obtenido: red privada de Azure
OK    | Antes, origen de la ruta | esperado: System Route | obtenido: System Route
Tipo de siguiente salto informado: VirtualNetworkPeering
OK    | Con la ruta: HTTP 80 desde el hub | esperado: BLOQUEADO | obtenido: BLOQUEADO
OK    | Con la ruta: SSH 22 desde el hub | esperado: BLOQUEADO | obtenido: BLOQUEADO
OK    | Con la ruta, siguiente salto | esperado: descartado | obtenido: descartado
OK    | Con la ruta, tabla responsable | esperado: rt-hub-diagnostico | obtenido: rt-hub-diagnostico
OK    | Con la ruta, ruta efectiva más específica | esperado: None User | obtenido: None User
OK    | Con la ruta, IP Flow Verify (no evalúa rutas): acceso | esperado: Allow | obtenido: Allow
OK    | Con la ruta, IP Flow Verify (no evalúa rutas): regla que decide | esperado: AllowVnetOutBound | obtenido: AllowVnetOutBound
OK    | Ruta retirada: HTTP 80 desde el hub | esperado: PERMITIDO | obtenido: PERMITIDO
OK    | Ruta retirada: SSH 22 desde el hub | esperado: PERMITIDO | obtenido: PERMITIDO
OK    | Ruta retirada, siguiente salto | esperado: red privada de Azure | obtenido: red privada de Azure
```
<!-- END:03-udr.txt -->

<!-- BEGIN:04-connection-monitor.txt -->
## Bloque: `04-connection-monitor.txt`
- **Generado (UTC):** `2026-11-29T01:24:30Z`

```text
OK    | Pruebas correctas antes del fallo | esperado: registrado | obtenido: registrado
OK    | Pruebas fallidas con la regla de bloqueo | esperado: registrado | obtenido: registrado
OK    | Pruebas correctas después de retirarla | esperado: registrado | obtenido: registrado

Consulta: queries/connection-monitor.kql
Comprobaciones    DestinationName    DestinationPort    Fallidas    Intervalo             Pruebas    SourceName    TableName      TestResult
----------------  -----------------  -----------------  ----------  --------------------  ---------  ------------  -------------  ------------
15                vm-spoke           80                 0           2026-11-29T00:35:00Z  5          vm-hub        PrimaryResult  Pass
6                 vm-spoke           80                 3           2026-11-29T00:40:00Z  2          vm-hub        PrimaryResult  Warning
18                vm-spoke           80                 0           2026-11-29T00:40:00Z  6          vm-hub        PrimaryResult  Pass
6                 vm-spoke           80                 6           2026-11-29T00:40:00Z  2          vm-hub        PrimaryResult  Fail
3                 vm-spoke           80                 2           2026-11-29T00:45:00Z  1          vm-hub        PrimaryResult  Warning
6                 vm-spoke           80                 6           2026-11-29T00:45:00Z  2          vm-hub        PrimaryResult  Fail
21                vm-spoke           80                 0           2026-11-29T00:45:00Z  7          vm-hub        PrimaryResult  Pass
30                vm-spoke           80                 0           2026-11-29T00:50:00Z  10         vm-hub        PrimaryResult  Pass
27                vm-spoke           80                 0           2026-11-29T00:55:00Z  9          vm-hub        PrimaryResult  Pass
3                 vm-spoke           80                 3           2026-11-29T00:55:00Z  1          vm-hub        PrimaryResult  Fail
30                vm-spoke           80                 30          2026-11-29T01:00:00Z  10         vm-hub        PrimaryResult  Fail
27                vm-spoke           80                 0           2026-11-29T01:05:00Z  9          vm-hub        PrimaryResult  Pass
3                 vm-spoke           80                 2           2026-11-29T01:05:00Z  1          vm-hub        PrimaryResult  Warning
30                vm-spoke           80                 0           2026-11-29T01:10:00Z  10         vm-hub        PrimaryResult  Pass
30                vm-spoke           80                 0           2026-11-29T01:15:00Z  10         vm-hub        PrimaryResult  Pass
6                 vm-spoke           80                 4           2026-11-29T01:20:00Z  2          vm-hub        PrimaryResult  Warning
9                 vm-spoke           80                 9           2026-11-29T01:20:00Z  3          vm-hub        PrimaryResult  Fail
9                 vm-spoke           80                 0           2026-11-29T01:20:00Z  3          vm-hub        PrimaryResult  Pass
```
<!-- END:04-connection-monitor.txt -->
