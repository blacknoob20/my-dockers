# Documentación — Integración Tryton con n8n

## Estructura

| Archivo | Contenido |
|---------|-----------|
| `00-instructivo-implementacion.txt` | Instructivo ASCII imprimible (80 col): implementa el flujo desde cero en cualquier instalacion (Tryton existente), con prerrequisitos, aceptacion y troubleshooting |
| `01-tryton-usuario-permisos.md` | Creación de usuario y grupo en Tryton |
| `02-tryton-protocolo-jsonrpc.md` | Protocolo JSON-RPC de Tryton |
| `03-integracion-n8n-tryton.md` | Sub-workflow de autenticación y consumo del login |
| `04-workflows-sincronizacion.md` | Workflows de sincronización Tryton → Snipe-IT (categorías, modelos, estados, activos) |
| `05-integracion-zammad-snipeit.md` | Enriquecimiento de tickets Zammad con activos Snipe-IT bajo demanda (webhook + objetos + trigger) |
| `07-csat-produccion.txt` | Manual ASCII vintage para infraestructura: pasos de n8n y Zammad para llevar la encuesta CSAT a producción, con placeholders y apéndice SQL de verificación |

## Specs

| Archivo | Contenido |
|---------|-----------|
| `.ai/specs/tryton-activos.md` | Spec canónico: arquitectura, contratos de entrada/salida, tablas de mapeo, errores conocidos |
| `.ai/specs/zammad-tickets.md` | Spec canónico: enriquecimiento de tickets Zammad con activos Snipe-IT bajo demanda |

Los exports de los workflows (snapshots de n8n) viven en `flows/` (IDs casa; en trabajo orquestador `3hh7DBsrq8A1rIQg`, users `yjyUYjVEaZ9UniSs`):

| Archivo | Workflow |
|---------|----------|
| `flows/tryton/Tryton login.json` | Autenticación (`Cnq2yvzVCRTKFld5`) |
| `flows/flujos-dev/Tryton sync snipe-IT assets orchestrator.json` | Orquestador (`BFfvossXQY8Ck5zh`) |
| `flows/flujos-dev/Tryton sync snipe-IT categories.json` | Categorías (`Ps2wicy3xI4n37nD`) |
| `flows/flujos-dev/Tryton sync snipe-IT models.json` | Modelos (`JODxuGjfCJ2wDobA`) |
| `flows/flujos-dev/Tryton sync snipe-IT status.json` | Status labels (`DFYH9aXY2QE6uJzl`) |
| `flows/flujos-dev/Tryton sync snipe-IT assets.json` | Ingest batch PG (`v6K5kipkr7UKp0fE`) |
| `flows/flujos-dev/Tryton sync snipe-IT users assets.json` | Titular-activo (`Yv8AlEkGEdwzRJrJ`) |
| `flows/zammad/Zammad enrich ticket assets.json` | Enriquecimiento de tickets (webhook ticket-created → Snipe-IT live → PUT ticket) |
| `flows/zammad/Zammad CSAT survey.json` | Encuesta CSAT (`wu8Kxou0m3t08yOd`; formulario + 5 checks de token expirable) |
| `flows/zammad/Zammad CSAT token issuer.json` | Emisión de `csat_token` (webhook `csat-token-issuer`, 2026-12-02) |

## Orden de lectura

1. **01** — Configurar usuario y permisos en Tryton
2. **02** — Entender el protocolo de comunicación
3. **03** — Implementar el sub-workflow de autenticación
4. **04** — Implementar los workflows de sincronización
5. **Spec** — Referencia canónica de contratos y casos límite

## Requisitos

- Tryton 6.x o superior
- n8n instalado (Docker o standalone)
- Usuario `svc_n8n` con permisos de solo lectura (`asset`, ver `01`) + rol PG RO al ERP para titulares (ver `01` §1.2b)
- Acceso a la API JSON-RPC de Tryton (`model.asset.search_read`, `model.asset.fields_get`, ver `02`)
- Variables de entorno `TRYTON_URL`, `TRYTON_DB`, `TRYTON_USER`, `TRYTON_PASS`, `TRYTON_DB_*`, `SNIPE_HOST`, `SNIPEIT_TOKEN` (ver `envs/n8n.env.example` y `03` §3.4)

## Mantenimiento de los exports

Al modificar un workflow en la UI de n8n, re-exportarlo:

```bash
docker compose exec n8n n8n export:workflow --id=<WORKFLOW_ID> --pretty --output=/tmp/<nombre>.json
docker compose cp n8n:/tmp/<nombre>.json flows/<Nombre workflow>.json
```

IDs de referencia (casa; ver `03` §3.1 y `envs/n8n-workflows.{casa,trabajo}.json` para trabajo):

| Workflow | ID |
|----------|----|
| Tryton login | `Cnq2yvzVCRTKFld5` |
| Tryton sync snipe-IT categories | `Ps2wicy3xI4n37nD` |
| Tryton sync snipe-IT models | `JODxuGjfCJ2wDobA` |
| Tryton sync snipe-IT status | `DFYH9aXY2QE6uJzl` |
| Tryton sync snipe-IT assets | `v6K5kipkr7UKp0fE` |
| Tryton sync snipe-IT users assets | `Yv8AlEkGEdwzRJrJ` |
| Tryton sync snipe-IT assets orchestrator | `BFfvossXQY8Ck5zh` |
