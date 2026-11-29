# Laboratorio 02C: Aislamiento de Azure SQL y Storage (Service Endpoints vs. Private Endpoints)

> **Estado:** Completado. Desplegado y probado en Azure el 2026-11-29 desde Cloud Shell (`westus3`, VM `Standard_D2as_v4`): 62 comprobaciones superadas.
> **Dominio AZ-305:** diseño de infraestructura (conectividad y protección de servicios PaaS).

## Escenario

Una aplicación en una VM usa Azure SQL Database y una cuenta de almacenamiento. Seguridad exige que los datos no queden accesibles desde cualquier red. El laboratorio parte con los servicios cerrados, los abre primero con **Service Endpoints** y después migra a **Private Endpoints** sin interrumpir el acceso.

Una segunda cuenta de almacenamiento representa la de un **tercero**: sirve para comprobar si desde la subred se pueden sacar datos hacia fuera.

| Fase | DNS visto por la VM | Aplicación (Blob y SQL) | Cuenta del tercero | Acceso público |
| :--- | :--- | :--- | :--- | :--- |
| Línea base | IP pública | Rechazados | Accesible | Habilitado, sin reglas |
| Service Endpoint | IP pública | Permitidos desde la subred | Accesible | Habilitado solo para la subred |
| Private Endpoint | IP privada | Permitidos | Accesible | Deshabilitado |
| Private Endpoint y regla NSG | IP privada | Permitidos | **Bloqueada** | Deshabilitado |

> **Sobre "bloquear todo el acceso público":** un Service Endpoint llega al endpoint **público** del servicio, así que necesita que siga habilitado y restringido con reglas de red. Solo con Private Endpoint se puede deshabilitar por completo.

## Habilidades demostradas

- Restricción de servicios PaaS por red con reglas de VNet y Service Endpoints.
- Private Link con zonas DNS privadas y migración sin corte.
- Control de exfiltración: Private Endpoint más filtrado de salida.
- Autenticación sin secretos: identidad administrada y Microsoft Entra, sin claves de Storage ni contraseñas de SQL.
- Todo con Azure CLI desde Cloud Shell, con scripts reejecutables y limpieza verificada.

## Arquitectura

```mermaid
flowchart LR
    CS["Cloud Shell"]
    subgraph VNET["vnet-paas 10.30.0.0/16"]
        subgraph APP["snet-app + nsg-app"]
            VM["vm-app (sin IP pública, identidad administrada)"]
        end
        subgraph PES["snet-pe"]
            PEB["pe-blob"]
            PEQ["pe-sql"]
        end
    end
    DNS["Zonas DNS privadas privatelink.*"]
    SQL["Azure SQL Database"]
    ST["Storage de la aplicación"]
    EXT["Storage de un tercero (simulado)"]
    NAT["NAT Gateway"]

    VM -->|"fase 2: Service Endpoint"| SQL
    VM -->|"fase 2: Service Endpoint"| ST
    VM -->|"fase 3: IP privada"| PEB --> ST
    VM -->|"fase 3: IP privada"| PEQ --> SQL
    VM -->|"salida pública"| NAT --> EXT
    DNS -.->|"resuelve a snet-pe"| VM
    CS -.->|"rechazado en fase 3"| SQL
```

## Service Endpoint o Private Endpoint

| Criterio | Service Endpoint | Private Endpoint (Private Link) |
| :--- | :--- | :--- |
| Dirección del servicio | Pública; el DNS no cambia | IP privada de la VNet; requiere DNS privado |
| Origen que ve el servicio | IP privada de la subred | IP privada del cliente |
| Acceso público | Debe seguir habilitado, con reglas | Se puede deshabilitar |
| Desde on-premises (VPN o ExpressRoute privado) | No por el endpoint; requiere reglas de IP públicas | Sí |
| Desde VNets emparejadas | Solo las subredes habilitadas y autorizadas | Sí, con conectividad y DNS |
| Exfiltración | El endpoint no limita el destino; hacen falta políticas de Service Endpoint u otro filtrado | Apunta a un recurso concreto; hay que bloquear además la salida pública |
| Costo | Sin cargo adicional | Por hora y por datos procesados |
| Complejidad | Baja | Mayor: DNS, subred y aprobación |

**Basta un Service Endpoint** cuando los clientes están en subredes de Azure conocidas, se acepta que el servicio conserve su endpoint público restringido y se busca simplicidad sin costo adicional.

**Se exige Private Endpoint** cuando la política prohíbe el acceso público, se necesita acceso privado desde on-premises o desde otras redes, o hay requisitos de protección contra fuga de datos.

## Decisiones de arquitectura (ADR)

| Decisión | Elección | Motivo | Alternativa |
| :--- | :--- | :--- | :--- |
| Autenticación a los datos | Identidad administrada de la VM | Sin secretos que guardar o rotar | Claves de cuenta, SAS o contraseña SQL |
| Permisos en SQL | Usuario contenido con solo `INSERT` en una tabla | Mínimo privilegio | Identidad de la VM como administrador del servidor |
| Creación del usuario | `CREATE USER ... WITH SID, TYPE = E` | No requiere que el servidor consulte Microsoft Graph | `FROM EXTERNAL PROVIDER` |
| Migración | Crear Private Endpoint y DNS, retirar las reglas de VNet y al final cerrar el acceso público | Sin corte para la aplicación; con el acceso público deshabilitado Azure SQL no permite editar reglas de firewall | Cerrar primero y crear después |
| Control de salida | Regla NSG con la etiqueta `Storage` | Demostración sin costo adicional | Azure Firewall con reglas FQDN ([Laboratorio 02B](../02b-azure-firewall-policy)) |

## Ejecución en Azure Cloud Shell (Bash)

**Prerrequisitos:** rol Owner (o Contributor más permiso para asignar roles), una región que admita Azure SQL y una VM pequeña, y `sqlcmd` en Cloud Shell.

```bash
cd 02c-private-endpoints-service-endpoints
./scripts/01-deploy.sh          # reejecutable
./scripts/02-test.sh all        # o una prueba a la vez, en orden
./scripts/03-cleanup.sh         # pide escribir BORRAR
```

| Subcomando | Qué hace |
| :--- | :--- |
| `baseline` | Quita endpoints y reglas: la VM es rechazada por SQL y Storage |
| `service-endpoint` | Habilita Service Endpoints y reglas de VNet |
| `private-endpoint` | Crea Private Endpoints y DNS, retira los Service Endpoints, deshabilita el acceso público y lo comprueba desde Cloud Shell |
| `exfiltration` | Bloquea la salida a Storage público y la restaura (requiere `private-endpoint`) |

| Variable (antes del primer despliegue) | Valor por defecto |
| :--- | :--- |
| `LOCATION` | `centralus`; si no sirve, otra región permitida |
| `VM_SIZE` | Automático: el primer tamaño pequeño disponible con cuota |
| `RG_PREFIX` | `rg-az305-2c` |

`all` puede tardar bastante: mantén activa la sesión de Cloud Shell. Si se corta, repite el subcomando interrumpido.

### Qué cambia el despliegue

- Crea una **regla de firewall temporal** en Azure SQL para la IP de Cloud Shell, crea el usuario de base de datos y la elimina.
- Instala en la VM `mssql-tools18` desde el repositorio de Microsoft y **acepta su licencia** (`ACCEPT_EULA=Y`).
- Asigna a la identidad de la VM el rol `Storage Blob Data Contributor` en las dos cuentas. En la cuenta del tercero simula credenciales que un atacante ya tendría.

### Suscripciones con restricciones (Azure for Students)

El despliegue comprueba la política de regiones y la cuota de vCPU. Si la región no admite crear servidores Azure SQL, prueba la siguiente; si el tamaño de VM no tiene capacidad, prueba otro.

## Resultados y evidencia

Ejecución del 2026-11-29 (hora local; la evidencia usa UTC). `baseline` y `service-endpoint` se ejecutaron con `./scripts/02-test.sh all`. `private-endpoint` falló en ese intento porque no se creó el grupo de zona DNS; tras corregir el script, se ejecutaron `private-endpoint` y `exfiltration` sobre los mismos recursos. Cada prueba guarda un bloque en [`evidence/EVIDENCIA-CONSOLIDADA.md`](./evidence/EVIDENCIA-CONSOLIDADA.md) **solo si todas sus comprobaciones pasan**. Las direcciones IP y los identificadores se ocultan.

| Bloque | Qué prueba | Comprobaciones | Resultado observado |
| :--- | :--- | :---: | :--- |
| `01-baseline.txt` | Servicios cerrados | 11/11 | La VM recibe `403 AuthorizationFailure` en Storage y el firewall de SQL la rechaza; la cuenta del tercero acepta datos |
| `02-service-endpoint.txt` | Reglas de VNet, rutas y DNS público | 11/11 | Acceso permitido desde la subred, DNS público, ruta `VirtualNetworkServiceEndpoint` |
| `03-private-endpoint.txt` | Migración, DNS privado y acceso público cerrado | 26/26 | La aplicación funciona durante la convivencia y después del cierre; desde Cloud Shell, Azure SQL rechaza la conexión |
| `04-exfiltracion.txt` | Bloqueo de la salida hacia terceros | 14/14 | Con Private Endpoint la VM aún escribe en la cuenta del tercero; con la regla NSG no, y Blob y SQL privados siguen funcionando |

### Comportamiento observado

| Observación | Detalle |
| :--- | :--- |
| Origen que ve Azure SQL | Dirección privada, tanto con Service Endpoint como con Private Endpoint |
| Zona `privatelink` vinculada sin registro A | La VM dejó de resolver los dos recursos con private endpoint (`not found`) y no pudo usarlos; la cuenta sin private endpoint siguió accesible |
| Private Endpoint no impide la exfiltración | Hizo falta filtrar además la salida pública |
| Consulta del grupo de zona DNS | El script dio por existente un grupo que no existía al consultarlo con `dns-zone-group show`; ahora lo cuenta con `list` y espera el registro A |
| Capacidad y cuota de VM | `centralus` y `eastus2` no tenían un tamaño candidato disponible; en `westus3`, `Standard_B1s` no tenía capacidad y se usó `Standard_D2as_v4` |

## Costos y limpieza

- Generan costo por tiempo de despliegue: VM y disco, NAT Gateway, IP pública, base de datos Basic, 2 private endpoints y 2 zonas DNS privadas.
- Generan costo por uso: datos procesados por NAT Gateway y Private Link, y operaciones de Storage.
- Precios vigentes: [Private Link](https://azure.microsoft.com/en-us/pricing/details/private-link/), [NAT Gateway](https://azure.microsoft.com/en-us/pricing/details/azure-nat-gateway/) y [Azure SQL Database](https://azure.microsoft.com/en-us/pricing/details/azure-sql-database/single/).
- Apagar la VM **no** detiene el cobro del resto.
- `03-cleanup.sh` elimina el grupo de recursos y lo verifica.

## Solución de problemas

| Síntoma | Revisión |
| :--- | :--- |
| Ninguna región permite la VM y Azure SQL | Revisa los avisos del paso 2 y exporta `LOCATION` |
| No se pudieron instalar las herramientas | Revisa la salida que muestra el script y repite el despliegue |
| No se pudo crear el usuario de base de datos | Comprueba `az account show` y `sqlcmd`; las reglas de firewall pueden tardar unos minutos |
| `403 AuthorizationPermissionMismatch` | El rol aún se propaga; repite la prueba |
| La VM sigue resolviendo la IP anterior | Caché DNS; la prueba reintenta |
| `DNS=sin respuesta` tras crear los private endpoints | Falta el registro A: revisa el grupo de zona DNS con `az network private-endpoint dns-zone-group list` y repite `private-endpoint` |
| Quedó la regla `deny-storage-public` | Repite `exfiltration`: empieza retirándola. Mientras exista, Run Command puede no devolver resultados |
| NXDOMAIN para un recurso público | Una zona `privatelink` vinculada afecta a recursos que tienen Private Endpoint en otra red; revisa *fallback to internet* |

## Limitaciones

- No hay conectividad híbrida: el acceso desde on-premises se explica, pero no se prueba.
- La cuenta del tercero está en la misma suscripción; solo representa un destino no autorizado.
- La regla NSG bloquea **toda** la salida a Storage público de la subred, incluido el de la plataforma: por eso la VM mide sola durante el bloqueo. En producción se diseñan excepciones o se filtra por FQDN.
- No se prueban las políticas de Service Endpoint ni el acceso desde VNets emparejadas.
- De la exfiltración solo se prueba Storage, no Azure SQL.
- Una sola región.

## Referencias

- [Service Endpoints](https://learn.microsoft.com/azure/virtual-network/virtual-network-service-endpoints-overview)
- [Private Link](https://learn.microsoft.com/azure/private-link/private-link-overview)
- [Zonas DNS de Private Endpoint](https://learn.microsoft.com/azure/private-link/private-endpoint-dns)
- [Configuración de conectividad de Azure SQL](https://learn.microsoft.com/azure/azure-sql/database/connectivity-settings)
- [Seguridad de red de Azure Storage](https://learn.microsoft.com/azure/storage/common/storage-network-security)
- [CREATE USER (Transact-SQL)](https://learn.microsoft.com/sql/t-sql/statements/create-user-transact-sql)
- [sqlcmd con token de Microsoft Entra en Linux](https://learn.microsoft.com/sql/connect/odbc/linux-mac/connecting-with-sqlcmd)
- [Run Command en Linux](https://learn.microsoft.com/azure/virtual-machines/linux/run-command)
