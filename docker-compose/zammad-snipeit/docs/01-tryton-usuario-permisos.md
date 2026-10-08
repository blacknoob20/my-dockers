# 1. Configuración de Tryton — Usuario y Permisos para n8n

## Objetivo

Crear un usuario de servicio en Tryton con permisos de solo lectura para extraer datos de activos vía la API JSON-RPC, más un acceso de solo lectura a la BD del ERP (PostgreSQL) para empleados activos del flujo titular-activo.

> Fuente canónica: `.ai/specs/tryton-activos.md` + snapshots en `flows/`. Script de referencia: `scripts/tryton-listar-activos.sh`. Variables: `envs/n8n.env.example` (`TRYTON_URL`, `TRYTON_DB`, `TRYTON_USER`, `TRYTON_PASS`, `TRYTON_DB_*`).

---

## 1.1 Crear el grupo `integracion_n8n`

### Ruta
`Administración → Usuarios → Grupos`

### Pasos
1. Clic en **Nuevo**
2. Completar:
   - **Nombre**: `integracion_n8n`
   - **Descripción**: Grupo de solo lectura para integración vía API
3. **Guardar**

---

## 1.2 Asignar permisos al grupo

En la pestaña **Accesos** del grupo, agregar permisos **solo de lectura** para los siguientes modelos:

### Modelo requerido (flujos vigentes)

| Modelo Tryton | Descripción | R | W | C | D |
|---------------|-------------|---|---|---|---|
| `asset` | Activos — modelo real usado por `model.asset.search_read` / `model.asset.fields_get` (NO `account.asset`) | ✔ | ❌ | ❌ | ❌ |

El sync filtra `asset_type_new in [6, 39, 40, 48, 61, 92]` (~9,565 activos de informática de ~19,339 totales) y lee `id`, `code`, `internal_code`, `name`, `asset_state`, `asset_type_new.rec_name`, `actual_value`, `category.rec_name`, `company.rec_name`, `current_owner.rec_name`, `asset_model.rec_name`, más `write_date` / `create_date` para el incremental. Ver `scripts/tryton-listar-activos.sh` y `docs/02-tryton-protocolo-jsonrpc.md`.

### Modelos opcionales (solo si se amplía la integración)

| Modelo Tryton | Descripción | R | W | C | D |
|---------------|-------------|---|---|---|---|
| `account.asset` | Activos con depreciación contable (alternativo, hoy no usado por el sync) | ✔ | ❌ | ❌ | ❌ |
| `company.employee` | Empleados (hoy se leen por PG directo, ver §1.2b) | ✔ | ❌ | ❌ | ❌ |
| `company.department` | Departamentos | ✔ | ❌ | ❌ | ❌ |
| `party.party` | Personas / Empresas | ✔ | ❌ | ❌ | ❌ |
| `party.address` | Direcciones | ✔ | ❌ | ❌ | ❌ |
| `party.contact_mechanism` | Teléfonos, correos, etc. | ✔ | ❌ | ❌ | ❌ |

> **Nota**: Los permisos en Tryton se asignan **por grupo**. El usuario solo necesita pertenecer al grupo correcto.

### 1.2b Acceso PG de solo lectura al ERP (flujo titular-activo)

El sub-workflow `Tryton sync snipe-IT users assets` NO usa `company.employee` por JSON-RPC: consulta empleados ACTIVOS con contrato vigente directo en PostgreSQL del ERP (`res_user.login` → `login@guayas.gob.ec`, `login LIKE '%.%'`, contrato más reciente por `DISTINCT ON`).

- Crear rol PG de solo lectura sobre la BD del ERP y configurarlo en `envs/n8n.env.example` (`TRYTON_DB_HOST`, `TRYTON_DB_PORT`, `TRYTON_DB_NAME`, `TRYTON_DB_USER`, `TRYTON_DB_PASSWORD`).
- En n8n corresponde a la credencial `ERP dbegob2bak (lectura)` (distinta de `Postgres account` de la BD `n8n`). Detalle del flujo en `.ai/specs/tryton-activos.md` § titular-activo y `docs/04-workflows-sincronizacion.md` §4.6.

---

## 1.3 Crear el usuario `svc_n8n`

### Ruta
`Administración → Usuarios → Usuarios`

### Pasos
1. Clic en **Nuevo**
2. Completar:
   - **Usuario**: `svc_n8n`
   - **Nombre completo**: `Integracion N8N`
   - **Correo electrónico**: (opcional)
3. En la pestaña **Grupos**, agregar el grupo `integracion_n8n`
4. En la pestaña **Preferencias**, definir la contraseña: `your_tryton_password_here` (ver `envs/n8n.env.example` `TRYTON_PASS`)
5. **Guardar**

---

## 1.4 Verificar acceso

### Prueba de login
```bash
curl -X POST "http://<tryton_host>:8000/<database>/" \
  -H "Content-Type: application/json" \
  -d '{
    "id": 0,
    "method": "common.db.login",
    "params": ["svc_n8n", {"password": "your_tryton_password_here", "device_cookie": null}, "es"]
  }'
```

### Respuesta esperada
```json
{
  "id": 0,
  "result": ["<uid>", "<session_token>"]
}
```
> Ejemplo: `uid 2160` en lab. El UID es dinámico por ambiente: úsalo de la respuesta del login, no lo hardcodees.

### Prueba de lectura de activos
```bash
AUTH=$(echo -n "svc_n8n:<uid>:<session_token>" | base64 -w0)

curl -X POST "http://<tryton_host>:8000/<database>/" \
  -H "Content-Type: application/json" \
  -H "Authorization: Session $AUTH" \
  -d '{
    "id": 0,
    "method": "model.asset.search_read",
    "params": [[["asset_type_new", "in", [6, 39, 40, 48, 61, 92]]], 0, 3, null, ["id", "code", "name", "asset_state", "asset_type_new.rec_name", "category.rec_name", "current_owner.rec_name"], {}]
  }'
```

---

## 1.5 Resumen de credenciales

| Campo | Lab | Prod |
|-------|-----|------|
| URL Tryton (`TRYTON_URL`) | `http://192.168.56.102:8000` | `https://financieroprueba.guayas.gob.ec` |
| Base de datos (`TRYTON_DB`) | `dbegoblocal` | `dbegob2bak` |
| Usuario (`TRYTON_USER`) | `svc_n8n` | `svc_n8n` |
| Contraseña (`TRYTON_PASS`) | (secreto, ver `envs/n8n.env`) | (secreto, ver `envs/n8n.env`) |
| Grupo | `integracion_n8n` | `integracion_n8n` |
| UID | (ejemplo lab: `2160`, dinámico por login) | (dinámico por login) |

> Los secretos reales viven en `envs/n8n.env` local (ignorado por git). El repo solo trackea `envs/n8n.env.example`. Ver `docs/manual-implementacion.md` §8.3.

---

## 1.6 Modelos disponibles en el servidor

### Modelo principal de activos
- **`asset`** — Modelo principal con ~19,339 registros (~9,565 de informática con `asset_type_new in [6, 39, 40, 48, 61, 92]`)
  - `code` — Código patrimonial (ej: `1410105-000001`)
  - `internal_code` — Código interno
  - `name` — Nombre/descripción
  - `asset_state` — Estado: `good`, `regular`, `bad`, `baja`, `repair`, `disuse`, `seized` (catálogo vía `model.asset.fields_get`)
  - `asset_type_new` / `asset_type_new.rec_name` — Tipo de activo (filtro de informática)
  - `asset_model.rec_name` — Modelo del activo
  - `actual_value` — Valor actual (`{"__class__": "Decimal", "decimal": "..."}`)
  - `category.rec_name` — Categoría
  - `company.rec_name` — Institución
  - `current_owner.rec_name` — Titular actual (`null` si sin asignar; el flujo users filtra `current_owner != null`)
  - `write_date` / `create_date` — Watermark del incremental (`OR(...) >= since`, ver `docs/02` §2.3 y `manual-implementacion.md` §9.3)

### Modelo de depreciación (alternativo)
- **`account.asset`** — Activos con información contable de depreciación (no usado por el sync vigente)
