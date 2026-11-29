# Laboratorio 02A: Hub-and-Spoke entre regiones y diagnóstico con Network Watcher

> **Estado:** Completado. Desplegado y probado en Azure el 2026-11-28 desde Cloud Shell (hub en `eastus` con `Standard_D2as_v4`, spoke en `westus2` con `Standard_B2ats_v2`): 45 comprobaciones superadas.
> **Dominio AZ-305:** diseño de infraestructura (conectividad y monitoreo de red).

## Escenario

Una red central (hub) y una red de cargas (spoke) en regiones distintas deben comunicarse de forma privada. Cuando la aplicación deja de responder, el equipo necesita demostrar si la causa es una regla de seguridad o una ruta.

La conectividad híbrida es **simulada**: no se despliega VPN Gateway ni ExpressRoute, y ambas redes están en Azure.

| Prueba | Resultado esperado |
| :--- | :--- |
| Peering global | Conectado en ambos sentidos, con rutas efectivas de peering |
| Conectividad privada | HTTP y SSH desde el hub, sin IP pública en las VM |
| Regla NSG de bloqueo | Falla HTTP, SSH sigue; IP Flow Verify nombra la regla |
| Ruta UDR sin siguiente salto | Fallan HTTP y SSH; Next Hop señala la tabla de rutas e IP Flow Verify sigue indicando *Allow* |
| Connection Monitor | Registra pruebas correctas, fallidas y de nuevo correctas |

## Habilidades demostradas

- Topología hub-spoke entre dos regiones con Global VNet Peering.
- Subredes privadas con salida explícita mediante NAT Gateway.
- Diagnóstico diferenciado de problemas de filtrado (NSG) y de enrutamiento (UDR).
- Monitoreo continuo con Connection Monitor y consultas KQL.
- Todo con Azure CLI desde Cloud Shell, con scripts reejecutables y limpieza verificada.

## Arquitectura

```mermaid
flowchart LR
    subgraph R1["Región del hub (eastus)"]
        subgraph HUB["vnet-hub 10.10.0.0/16"]
            VM1["vm-hub (sin IP pública)"]
        end
        NAT1["natgw-hub"]
    end
    subgraph R2["Región del spoke (westus2)"]
        subgraph SPOKE["vnet-spoke 10.20.0.0/16"]
            VM2["vm-spoke: HTTP 80 (sin IP pública)"]
        end
        NAT2["natgw-spoke"]
    end
    NW["Network Watcher: IP Flow Verify, Next Hop, Connection Monitor"]
    LAW["Log Analytics"]
    NET["Internet"]

    VM1 <-->|"Global VNet Peering: tráfico privado"| VM2
    VM1 --> NAT1 --> NET
    VM2 --> NAT2 --> NET
    NW -.->|"diagnostica"| HUB
    NW -.->|"diagnostica"| SPOKE
    NW -->|"resultados"| LAW
```

NAT Gateway solo da salida a Internet (agentes y Run Command). El tráfico entre las VNets usa el peering, que viaja por la red troncal de Microsoft sin pasar por Internet.

## Qué herramienta usar

| Pregunta | Herramienta | Qué no responde |
| :--- | :--- | :--- |
| ¿Una regla de seguridad permite este paquete? ¿Cuál? | IP Flow Verify | No evalúa rutas |
| ¿A dónde se envía el paquete y por qué tabla? | Next Hop | No evalúa reglas NSG |
| ¿Qué reglas y rutas se aplican realmente a la NIC? | Reglas y rutas efectivas | No prueba la conexión |
| ¿La conexión funciona ahora y a lo largo del tiempo? | Connection Monitor | No siempre indica la causa |

Las pruebas combinan las cuatro: el bloqueo por NSG y el bloqueo por ruta producen el mismo síntoma, pero se diagnostican con herramientas distintas.

## Decisiones de arquitectura (ADR)

| Decisión | Elección | Motivo | Alternativa |
| :--- | :--- | :--- | :--- |
| Conexión entre regiones | Global VNet Peering | Conectividad privada sin puertas de enlace que administrar | VPN Gateway (cifrado IPsec, tránsito hacia on-premises); Virtual WAN |
| Híbrido real | No desplegado | Costo y falta de un sitio on-premises | VPN sitio a sitio o ExpressRoute |
| Salida a Internet | NAT Gateway por región | Método explícito recomendado para subredes privadas | IP pública por VM, balanceador o firewall |
| Acceso a las VM | Run Command | No expone puertos de administración | Azure Bastion |
| Fallo de ruta | UDR `/32` con siguiente salto `None` | Reproducible y sin dispositivos adicionales | Ruta hacia un NVA mal configurado |

El peering **no es transitivo**: si dos spokes se conectan solo con el hub, necesitan un dispositivo de enrutamiento o un peering directo para comunicarse (ver el [Laboratorio 02B](../02b-azure-firewall-policy)).

## Ejecución en Azure Cloud Shell (Bash)

**Prerrequisitos:** rol Contributor o superior, dos regiones permitidas y cuota para una VM pequeña en cada una.

```bash
cd 02a-hubspoke-peering-network-watcher
./scripts/01-deploy.sh          # reejecutable
./scripts/02-test.sh all        # o una prueba a la vez
./scripts/03-cleanup.sh         # pide escribir BORRAR
```

| Subcomando | Qué hace |
| :--- | :--- |
| `peering` | Estado del peering, rutas efectivas, latencia y conectividad |
| `nsg` | Agrega una regla de denegación, la diagnostica y la retira |
| `udr` | Agrega una ruta sin siguiente salto, la diagnostica y la retira |
| `monitor` | Comprueba en Log Analytics las fases correcta, fallida y recuperada |

| Variable (antes del primer despliegue) | Valor por defecto |
| :--- | :--- |
| `LOCATION` | `eastus` (hub); si no sirve, otra región permitida |
| `LOCATION_SPOKE` | `westus2` (spoke); si no sirve, otra región permitida distinta |
| `VM_SIZE` | Automático: `Standard_B1s` si está disponible; si no, otro tamaño pequeño con cuota |
| `RG_PREFIX` | `rg-az305-2a` |

La prueba `monitor` espera la ingesta de logs y puede durar bastante. Cloud Shell cierra la sesión tras unos 20 minutos sin actividad: mantenla activa. Si se corta, vuelve a ejecutar el mismo subcomando.

### Suscripciones con restricciones (Azure for Students)

Antes de crear recursos, el despliegue comprueba para cada región:

1. Si Azure Policy la permite.
2. Qué tamaños de VM están disponibles.
3. La cuota de vCPU regional y por familia.

Las regiones y los tamaños elegidos se muestran en pantalla.

Un tamaño puede aparecer disponible y aun así fallar con `SkuNotAvailable` por falta momentánea de capacidad. En ese caso, el despliegue prueba el siguiente tamaño con cuota en la misma región. Si definiste `VM_SIZE`, no lo cambia.

## Resultados y evidencia

Ejecución del 2026-11-28 (hora local; la evidencia usa UTC). `peering` y `nsg` se ejecutaron con `./scripts/02-test.sh all`; `udr` y `monitor`, por separado. Cada prueba guarda un bloque en [`evidence/EVIDENCIA-CONSOLIDADA.md`](./evidence/EVIDENCIA-CONSOLIDADA.md) **solo si todas sus comprobaciones pasan**. Las direcciones IP y los identificadores se ocultan.

| Bloque | Qué prueba | Comprobaciones | Resultado observado |
| :--- | :--- | :---: | :--- |
| `01-peering.txt` | Peering, rutas y conectividad | 14/14 | Peering conectado en ambos sentidos, ruta efectiva `VNetGlobalPeering`, HTTP y SSH desde el hub, VM sin IP pública |
| `02-nsg.txt` | IP Flow Verify | 16/16 | HTTP bloqueado y SSH permitido; IP Flow Verify nombra `deny-http-from-hub` y Next Hop no cambia |
| `03-udr.txt` | Next Hop y ruta efectiva | 12/12 | HTTP y SSH bloqueados; Next Hop señala `rt-hub-diagnostico` e IP Flow Verify sigue indicando *Allow* |
| `04-connection-monitor.txt` | Connection Monitor y logs | 3/3 | Pruebas correctas, fallidas con la regla y correctas al retirarla |

> **Cómo leer `01-peering.txt`:** en las líneas `Valor de defaultOutboundAccess en snet-... | esperado: false | obtenido: false`, `false` significa que el acceso de salida predeterminado de Azure está **deshabilitado** (subred privada), que es el resultado buscado.

> **Cómo leer la tabla de `04-connection-monitor.txt`:** tiene una fila por intervalo y resultado, y abarca las últimas 3 horas. Por eso incluye también los bloqueos provocados por `nsg` y `udr`. `Warning` aparece en muestras donde solo falló una parte de las comprobaciones.

### Comportamiento observado

| Observación | Detalle |
| :--- | :--- |
| Latencia entre `eastus` y `westus2` | 58,7 / 58,8 / 58,9 ms (mínima, media y máxima de 10 pings) |
| Nombre del salto por peering | Next Hop informa `VirtualNetworkPeering`; la ruta efectiva, `VNetGlobalPeering` |
| Next Hop después de agregar una UDR | Una consulta inmediata todavía informaba `System Route` con el tráfico ya bloqueado. Al repetir la prueba con reintentos, informó la tabla de rutas |
| Mismo síntoma, causa distinta | Con la regla NSG, IP Flow Verify indica *Deny*; con la UDR indica *Allow* y el problema se ve en Next Hop y en la ruta efectiva |
| Capacidad de VM | `Standard_B1s` aparecía disponible en `westus2`, pero falló con `SkuNotAvailable`; el despliegue cambió a `Standard_B2ats_v2` en la misma región |

Consultas KQL: carpeta [`queries/`](./queries).

## Costos y limpieza

- Generan costo por tiempo de despliegue: 2 NAT Gateway, 2 IP públicas, 2 VM y sus discos.
- Generan costo por uso: datos a través del peering global, datos procesados por NAT Gateway, ingesta de logs y pruebas de Connection Monitor.
- Precios vigentes: [NAT Gateway](https://azure.microsoft.com/en-us/pricing/details/azure-nat-gateway/), [Network Watcher](https://azure.microsoft.com/en-us/pricing/details/network-watcher/) y [Virtual Network](https://azure.microsoft.com/pricing/details/virtual-network/).
- Apagar las VM **no** detiene el cobro de NAT Gateway.
- El Connection Monitor se crea en `NetworkWatcherRG`: borrar solo el grupo del laboratorio no lo elimina. `03-cleanup.sh` borra ambos y lo verifica. `NetworkWatcherRG` se conserva.

## Solución de problemas

| Síntoma | Revisión |
| :--- | :--- |
| No hay región y tamaño válidos | Revisa los avisos del paso 1; exporta `LOCATION`, `LOCATION_SPOKE` o `VM_SIZE` |
| `SkuNotAvailable` en todos los tamaños | Ejecuta la limpieza y despliega con otra región, por ejemplo `LOCATION_SPOKE=centralus` |
| `The content for this response was already consumed` | Fallo de Azure CLI al mostrar un error; la causa real aparece más arriba (`Code:` y `Message:`) |
| El servidor web no responde | Revisa la respuesta que muestra el script; tras corregir, elimina `vm-spoke` y repite |
| IP Flow Verify muestra el estado anterior | La regla tarda en aplicarse; la prueba reintenta |
| `udr`: Next Hop aún informa `System Route` | La prueba reintenta hasta 12 veces; si no cambia, revisa la ruta efectiva y repite `udr` |
| `monitor` no encuentra resultados | Comprueba la extensión de Network Watcher en `vm-hub` y repite `monitor` |
| Quedó la regla o la ruta temporal | Repite `nsg` o `udr`: cada prueba empieza retirando su cambio |
| Cloud Shell pierde la sesión durante la limpieza | Vuelve a la carpeta del laboratorio, recupera la sesión y ejecuta `./scripts/03-cleanup.sh --verify` |

## Limitaciones

- No hay conectividad híbrida real (VPN o ExpressRoute) ni tránsito entre varios spokes.
- No se prueban registros de flujo de red virtual.
- La latencia medida es informativa y depende de las regiones elegidas.
- Una sola zona por región.

## Referencias

- [Next Hop](https://learn.microsoft.com/azure/network-watcher/next-hop-overview)
- [IP Flow Verify](https://learn.microsoft.com/azure/network-watcher/ip-flow-verify-overview)
- [Connection Monitor](https://learn.microsoft.com/azure/network-watcher/connection-monitor-overview)
- [Agente de Network Watcher para Linux](https://learn.microsoft.com/azure/network-watcher/network-watcher-agent-linux)
- [Acceso de salida predeterminado](https://learn.microsoft.com/azure/virtual-network/ip-services/default-outbound-access)
- [Preguntas frecuentes de Virtual Network](https://learn.microsoft.com/azure/virtual-network/virtual-networks-faq)
- [Conectividad entre regiones](https://learn.microsoft.com/en-us/azure/networking/design-guide/cross-region)
