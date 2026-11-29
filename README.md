# Azure Solutions Architect Expert (AZ-305) — Architecture Labs

![Azure](https://img.shields.io/badge/Microsoft%20Azure-AZ--305-0078D4?logo=microsoftazure&logoColor=white)
![IaC](https://img.shields.io/badge/IaC-Azure%20CLI-4EAA25?logo=gnubash&logoColor=white)
![FinOps](https://img.shields.io/badge/FinOps-Cost%20Governed-success)

Repositorio de laboratorios prácticos diseñados para validar decisiones de arquitectura empresarial en Microsoft Azure bajo los dominios oficiales de la certificación **AZ-305 (Designing Microsoft Azure Infrastructure Solutions)**, operando con control estricto de cuotas (4 vCPUs por región) y destrucción auditada de recursos.

---

## Índice de Laboratorios

| # | Dominio AZ-305 | Laboratorio | Servicios Clave | Estado |
| :--- | :--- | :--- | :--- | :--- |
| **01** | Continuidad Empresarial (BCDR) | [`01-bcdr-sql-backup-keyvault`](./01-bcdr-sql-backup-keyvault) | Azure SQL Failover Groups, Storage GZRS, Azure Backup (RSV), Key Vault | Completado |
| **01B** | Continuidad Empresarial (BCDR) | [`01b-bcdr-asr-azure-backup`](./01b-bcdr-asr-azure-backup) | Azure Site Recovery, Azure Backup con retención a largo plazo, Storage GZRS | En validación |
| **01C** | Continuidad Empresarial y Seguridad | [`01c-keyvault-backup-restore`](./01c-keyvault-backup-restore) | Azure Key Vault, RBAC, backup y restore entre regiones, Log Analytics | Completado |
| **02A** | Redes e Hibridez | [`02a-hubspoke-peering-network-watcher`](./02a-hubspoke-peering-network-watcher) | Global VNet Peering, NSG, UDR, NAT Gateway, Network Watcher | Completado |
| **02B** | Redes y Seguridad | [`02b-azure-firewall-policy`](./02b-azure-firewall-policy) | Azure Firewall Standard, Firewall Policy jerárquica, hub-spoke, DNAT, Threat Intelligence | Completado |
| **02C** | Redes y Seguridad | [`02c-private-endpoints-service-endpoints`](./02c-private-endpoints-service-endpoints) | Azure SQL, Storage, Service Endpoints, Private Link, DNS privado, identidad administrada | Completado |
| **02D** | Redes y Seguridad | Próximo | Application Gateway con WAF, TLS y enrutamiento por ruta | Planificado |
| **03** | Integración de Datos | [`03-data-integration-adf-servicebus`](./03-data-integration-adf-servicebus) | Azure Data Factory, ADLS Gen2, Service Bus, Managed Identities | Planificado |

---

## Inicio rápido en Azure Cloud Shell

```bash
git clone https://github.com/gcampos98/azure-az305-architecture-labs.git
cd azure-az305-architecture-labs
bash shared/validate.sh              # no crea recursos
cd 01c-keyvault-backup-restore       # o el laboratorio que quieras ejecutar
./scripts/01-deploy.sh
```

* Sigue el README de cada laboratorio para las pruebas y la limpieza.
* En una sesión efímera los archivos se pierden al cerrar Cloud Shell: publica o descarga la evidencia antes. Con almacenamiento montado se conservan en `$HOME`.

---

## Estándares de Implementación y Gobernanza

* **Automatización reproducible:** Cada laboratorio implementado separa aprovisionamiento (`01-deploy.sh`), pruebas (`02-test*.sh`) y destrucción ordenada (`03-cleanup.sh`). Las funciones comunes de 01B, 01C, 02A, 02B y 02C están en [`shared/`](./shared).
* **Ejecución:** todos los despliegues y pruebas se realizan desde Azure Cloud Shell (Bash).
* **Calidad:** antes de publicar cambios, [`shared/validate.sh`](./shared/validate.sh) revisa la sintaxis y ejecuta ShellCheck desde Cloud Shell.
* **Evidencia técnica sanitizada:** Se documentan salidas reales de consola y pruebas funcionales eliminando identificadores sensibles (`Subscription ID`, credenciales y secretos).
* **Gobernanza FinOps:** Se eligen SKUs de bajo costo cuando cumplen el objetivo del laboratorio (no todos son gratuitos). Al finalizar se ejecuta la limpieza y se verifica; los elementos en *soft delete* pueden persistir según la política del servicio.
