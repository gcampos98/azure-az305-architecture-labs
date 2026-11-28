# Laboratorio 02B: Azure Firewall con administración basada en políticas

> **Estado:** Completado. Desplegado y probado en Azure el 2026-11-28 desde Cloud Shell (`eastus`, VM `Standard_D2as_v4`): 45 comprobaciones superadas.
> **Dominio AZ-305:** diseño de infraestructura (seguridad de red) y gobierno.

## Escenario

El equipo central de seguridad define una línea base que ningún entorno puede saltarse. Cada entorno agrega sus propias reglas. Todo el tráfico de las cargas pasa por un firewall central.

| Prueba | Resultado esperado |
| :--- | :--- |
| Asociación y herencia | El firewall usa la política hija, que hereda de la padre |
| Salida a un sitio permitido por la hija | Funciona y sale con la IP pública del firewall |
| Sitio que la hija permite y la padre deniega | Bloqueado: la padre gana aunque su prioridad numérica sea mayor |
| Sitio sin regla | Bloqueado: denegación por defecto |
| Cliente → web por HTTP / SSH | HTTP permitido, SSH denegado |
| Publicación de la web interna | DNAT solo desde tu IP; la web no tiene IP pública |
| FQDN malicioso de prueba | Bloqueado por Threat Intelligence aunque exista una regla que lo permite |
| Cambio en la padre o en la hija | Se aplica sin modificar el firewall |

## Habilidades demostradas

- Topología hub-spoke con rutas definidas por el usuario y salida predeterminada deshabilitada.
- Firewall Policy jerárquica (padre e hija), grupos de reglas y reglas DNAT, de red y de aplicación.
- DNS proxy, Threat Intelligence en modo *Deny* y logs estructurados en Log Analytics.
- Pruebas positivas y negativas automatizadas, con controles que evitan falsos resultados.
- Todo con Azure CLI desde Cloud Shell, con scripts reejecutables y limpieza verificada.

## Arquitectura

```mermaid
flowchart LR
    ADMIN["Cloud Shell"]
    NET["Internet"]
    subgraph POL["Gobierno"]
        P["Política padre: afwp-corp-base"]
        C["Política hija: afwp-prod-child"]
        P -->|"hereda"| C
    end
    subgraph HUB["vnet-hub 10.0.0.0/16"]
        FW["Azure Firewall Standard: afw-hub"]
    end
    subgraph S1["vnet-spoke-client 10.1.0.0/16"]
        VM1["vm-client (sin IP pública)"]
    end
    subgraph S2["vnet-spoke-web 10.2.0.0/16"]
        VM2["vm-web: HTTP 80 (sin IP pública)"]
    end
    LAW["Log Analytics: tablas AZFW"]

    C -->|"asociada"| FW
    ADMIN -->|"DNAT TCP 80"| FW
    VM1 -->|"0.0.0.0/0 y DNS"| FW
    FW -->|"HTTP 80 permitido"| VM2
    FW -->|"reglas de aplicación"| NET
    FW --> LAW
```

Los spokes no tienen peering entre sí. El tráfico entre ellos solo existe si pasa por el firewall y una regla lo permite.

## Reglas del laboratorio

| Política | Grupo de reglas (prioridad) | Tipo y acción | Regla |
| :--- | :--- | :--- | :--- |
| Padre | `rcg-corp-network` (400) | Red, Allow | Spokes → `AzureCloud` TCP 443 (plataforma y Run Command) |
| Padre | `rcg-corp-application` (500) | Aplicación, Deny | `wikipedia.org` y subdominios |
| Hija | `rcg-prod-dnat` (100) | DNAT | Tu IP → IP pública:80 → `10.2.1.10:80` |
| Hija | `rcg-prod-network` (150) | Red, Allow | Subred cliente → subred web TCP 80 |
| Hija | `rcg-prod-application` (200) | Aplicación, Allow | `www.google.com`, `www.wikipedia.org`, `api.ipify.org` y el FQDN de prueba |

## Cómo se procesan las reglas

| Orden | Regla |
| :--- | :--- |
| 1 | Threat Intelligence se evalúa antes que cualquier regla |
| 2 | Por tipo: DNAT, luego red, luego aplicación, sin importar la prioridad numérica |
| 3 | Los grupos heredados de la padre se evalúan antes que los de la hija del mismo tipo |
| 4 | Dentro de una política, gana el número de prioridad más bajo (100 a 65000) |
| 5 | La primera coincidencia termina la evaluación: si una regla de red coincide, no se miran las de aplicación |
| 6 | Sin coincidencias, el tráfico se deniega |

La consecuencia práctica del punto 5: `AzureCloud:443` es una regla de red amplia, así que el tráfico HTTPS hacia servicios alojados en Azure **no pasa por las reglas de aplicación**. Por eso los destinos de prueba no están alojados en Azure. En producción conviene acotar esa regla.

## Qué hereda una política hija

| Elemento | ¿Se hereda? |
| :--- | :--- |
| Reglas de red y de aplicación | Sí, con precedencia sobre las de la hija |
| Reglas NAT | **No**: se definen en la hija |
| Modo de Threat Intelligence | Sí; la hija solo puede ser más estricta |
| Lista de excepciones de Threat Intelligence | Sí; la hija puede agregar entradas |
| Configuración DNS (DNS proxy) | Sí; la hija puede sobrescribirla |
| Cambios posteriores en la padre | Se aplican automáticamente a los firewalls de las hijas |

La padre y la hija deben estar en la misma región.

## Decisiones de arquitectura (ADR)

| Decisión | Elección | Motivo | Alternativa |
| :--- | :--- | :--- | :--- |
| Administración | Firewall Policy | Es el método recomendado; la política es un recurso reutilizable y jerárquico | Reglas clásicas, configuradas por firewall |
| Jerarquía | Padre corporativa e hija por entorno | Separa lo obligatorio de lo propio de cada equipo | Una sola política |
| Nivel | Standard | Cubre DNS proxy y Threat Intelligence en modo Deny | Basic (Threat Intelligence solo alerta); Premium (TLS inspection, IDPS, filtrado por URL) |
| Topología | Hub-spoke administrada por el cliente | Permite ver rutas, peering y reglas | Virtual WAN con hub seguro |
| Acceso a las VM | Run Command, sin IP pública | No expone puertos de administración | Azure Bastion |
| NSG | Reglas predeterminadas en cada spoke | Defensa en profundidad sin ocultar el efecto del firewall | Reglas NSG por carga |
| Logs | Tablas por categoría (`resource-specific`) | Consultas más simples y con esquema fijo | Tabla `AzureDiagnostics` |

## Ejecución en Azure Cloud Shell (Bash)

**Prerrequisitos:** rol para crear recursos en la suscripción (Contributor o superior) y cuota para 2 VM pequeñas (entre 2 y 4 vCPU en total).

```bash
cd 02b-azure-firewall-policy
./scripts/01-deploy.sh          # reejecutable; el firewall tarda varios minutos
./scripts/02-test.sh all        # o una prueba a la vez
./scripts/03-cleanup.sh         # pide escribir BORRAR
```

| Subcomando | Qué hace |
| :--- | :--- |
| `hierarchy` | Herencia entre políticas y asociación al firewall |
| `routing` | Rutas efectivas, DNS proxy y VM sin IP pública |
| `egress` | Permitido, denegado por la padre y denegado por defecto |
| `eastwest` | Cliente → web: HTTP permitido, SSH denegado |
| `dnat` | Actualiza la regla con tu IP actual y prueba desde Cloud Shell |
| `threatintel` | Bloqueo por Threat Intelligence |
| `policy-change` | Agrega y retira reglas temporales en la padre y en la hija |
| `logs` | Comprueba los registros en Log Analytics (ejecutar al final) |

| Variable (antes del primer despliegue) | Valor por defecto |
| :--- | :--- |
| `LOCATION` | `eastus`; si no sirve, la primera región permitida que sirva |
| `RG_PREFIX` | `rg-az305-2b` |
| `VM_SIZE` | Automático: el primer tamaño pequeño disponible y con cuota |
| `MY_IP` | Se detecta; admite una IPv4 o un rango `/24` a `/32` |

Cloud Shell cierra la sesión tras unos 20 minutos sin actividad. Si se corta, vuelve a ejecutar el mismo comando.

### Suscripciones con restricciones (Azure for Students)

El despliegue comprueba, antes de crear recursos:

1. Las regiones que permite Azure Policy.
2. Los tamaños de VM disponibles para la suscripción en cada región.
3. La cuota de vCPU regional y por familia.

Si `eastus` no cumple y no exportaste `LOCATION`, prueba las demás regiones permitidas. La región y el tamaño elegidos se muestran en pantalla. Azure Firewall consume crédito por cada hora desplegada, así que ejecuta la limpieza al terminar.

## Resultados y evidencia

Ejecución del 2026-11-28 con `./scripts/02-test.sh all`. Cada prueba guarda un bloque en [`evidence/EVIDENCIA-CONSOLIDADA.md`](./evidence/EVIDENCIA-CONSOLIDADA.md) **solo si todas sus comprobaciones pasan**. Las direcciones IP y los identificadores se ocultan.

| Bloque | Qué prueba | Comprobaciones | Resultado observado |
| :--- | :--- | :---: | :--- |
| `01-jerarquia.txt` | Herencia y asociación | 8/8 | El firewall usa la hija; la padre no tiene firewalls asociados directamente |
| `02-enrutamiento.txt` | Rutas, DNS y exposición | 8/8 | La ruta predeterminada apunta al firewall, la salida predeterminada de las subredes está deshabilitada y las VM no tienen IP pública |
| `03-salida-internet.txt` | Reglas de aplicación | 7/7 | La denegación de la padre prevalece; la salida usa la IP pública del firewall |
| `04-este-oeste.txt` | Reglas de red | 4/4 | TCP 80 permitido y TCP 22 bloqueado, con ambos servicios escuchando |
| `05-dnat.txt` | DNAT y SNAT | 3/3 | Puerto 80 publicado, 8080 bloqueado; la web ve un origen de `AzureFirewallSubnet` |
| `06-threat-intel.txt` | Threat Intelligence | 2/2 | Bloqueado aunque existe una regla que lo permite |
| `07-cambios-de-politica.txt` | Cambios centralizados | 7/7 | Los cambios en la padre y en la hija se aplicaron sin modificar la asociación |
| `08-logs.txt` | Registros en Log Analytics | 6/6 | Reglas de aplicación, red y NAT, Threat Intelligence y DNS proxy registrados |

> **Cómo leer `02-enrutamiento.txt`:** en las líneas `Salida predeterminada deshabilitada en snet-... | esperado: false | obtenido: false`, el valor corresponde a la propiedad `defaultOutboundAccess` de la subred. `false` significa que el acceso de salida predeterminado de Azure está **deshabilitado**, que es el resultado buscado.

### Comportamiento observado

| Observación | Detalle |
| :--- | :--- |
| Bloqueo en HTTP | El cliente recibe `HTTP 470` |
| Bloqueo en HTTPS | No hay respuesta HTTP: `curl` termina con el código 35 (falla el establecimiento TLS) |
| Tiempo de un cambio de política | Entre 194 y 197 s por comando, tanto en la padre como en la hija |
| Denegación por defecto en logs | Las filas sin política ni regla corresponden a tráfico sin coincidencia, como `www.kernel.org` |
| Threat Intelligence en logs | Un bloqueo del FQDN de prueba y tres registros sin FQDN (`Destination Reported by Threat Intelligence`) cuyo origen no se analizó |

Consultas KQL: carpeta [`queries/`](./queries).

## Costos y limpieza

- **Azure Firewall cobra por cada hora de despliegue, haya o no tráfico, más los datos procesados.** Es el costo principal: despliega, prueba y limpia el mismo día.
- También generan costo las 2 VM, sus discos, la IP pública y la ingestión de logs.
- Consulta el precio vigente en la [página de precios de Azure Firewall](https://azure.microsoft.com/pricing/details/azure-firewall/).
- Una política asociada a un solo firewall no tiene cargo propio; asociada a varios, sí.
- Apagar las VM **no** detiene el cobro del firewall. La limpieza borra el grupo completo y comprueba que ya no exista.

## Solución de problemas

| Síntoma | Revisión |
| :--- | :--- |
| `AnotherOperationInProgress` o política en actualización | Los scripts reintentan; si persiste, espera unos minutos y repite |
| `dnat` no responde | La IP de Cloud Shell puede diferir: exporta `MY_IP` (por ejemplo, tu rango `/24`) y repite |
| Una sonda queda `INDETERMINADO` | El destino falló por DNS o tiempo de espera; repite la prueba y revisa `logs` |
| Run Command no devuelve salida | Confirma la regla `allow-azure-443` en la política padre y la ruta efectiva |
| `logs` no encuentra registros | La primera ingesta puede tardar; ejecuta las pruebas y repite `logs` |
| Ningún tamaño de VM o región válida | Revisa los avisos del paso 1; exporta `VM_SIZE` o `LOCATION` |
| `SkuNotAvailable` al crear una VM | Falta capacidad: repite con otro `VM_SIZE` |
| El servidor web no responde en el paso 11 | Revisa la respuesta que muestra el script. Tras corregir `cloud-init`, elimina `vm-web` y repite el despliegue |
| `cloud-init` informa `unacceptable character` | Usa solo caracteres ASCII: Azure CLI codifica `--custom-data` en Latin-1 y una tilde invalida todo el archivo |
| Aviso `Consider upgrading security ... Trusted Launch` | Es informativo; no detiene el despliegue |
| `RequestDisallowedByAzure` | La región no está permitida: limpia y repite con otra `LOCATION` |

## Limitaciones

- No se prueban funciones Premium (TLS inspection, IDPS, filtrado por URL).
- En HTTPS no hay inspección TLS: las reglas de aplicación deciden por el nombre del servidor (SNI).
- La regla `AzureCloud:443` es amplia y está pensada para el laboratorio.
- El script no indica `--security-type` al crear las VM: Trusted Launch no se exige ni se prueba.
- La no herencia de reglas NAT se documenta pero no se prueba.
- Una sola región, sin zonas de disponibilidad ni Virtual WAN.
- Los scripts crean las reglas que faltan, pero no corrigen reglas editadas a mano.

## Referencias

- [Lógica de procesamiento de reglas](https://learn.microsoft.com/azure/firewall/rule-processing)
- [Políticas de Azure Firewall y herencia](https://learn.microsoft.com/azure/firewall-manager/policy-overview)
- [Configuración DNS](https://learn.microsoft.com/azure/firewall/dns-settings)
- [Elegir el nivel de Azure Firewall](https://learn.microsoft.com/azure/firewall/choose-firewall-sku)
- [Run Command en Linux](https://learn.microsoft.com/azure/virtual-machines/linux/run-command)
