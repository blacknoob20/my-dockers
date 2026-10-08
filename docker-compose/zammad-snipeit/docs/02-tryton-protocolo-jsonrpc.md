# 2. Protocolo JSON-RPC de Tryton

## Objetivo

Documentar el protocolo de comunicación con la API de Tryton para construir integraciones en n8n u otros sistemas.

---

## 2.1 Endpoint

```
POST {{$env.TRYTON_URL}}/{{$env.TRYTON_DB}}/
```

| Env | Lab | Prod |
|-----|-----|------|
| `TRYTON_URL` | `http://192.168.56.102:8000` | `https://financieroprueba.guayas.gob.ec` |
| `TRYTON_DB` | `dbegoblocal` | `dbegob2bak` |

| Header | Valor | Nota |
|--------|-------|------|
| `Content-Type` | `application/json` | Obligatorio |
| `Host` | `{{ $env.TRYTON_HTTP_HOST }}` (solo si el Tryton lo exige; ej. proxy con SNI) | Los 5 nodos Tryton usan `={{ $env.TRYTON_HTTP_HOST \|\| "financieroprueba.guayas.gob.ec" }}` (fallback legacy; ver `flows/tryton/Tryton login.json`). Sin la variable solo aplica al prod historico; en instalaciones nuevas definir `TRYTON_HTTP_HOST` (ver `envs/n8n.env.example` y `docs/00-instructivo-implementacion.txt`) |
| `Authorization` | `Session <base64(user:uid:session)>` | Solo requests autenticados (ver §2.2) |

> **Importante**: Usar `application/json`, NO `application/json-rpc`.

---

## 2.2 Autenticación

### Paso 1: Login

```json
{
  "id": 0,
  "method": "common.db.login",
  "params": [
    "<user>",
    {"password": "<password>", "device_cookie": null},
    "es"
  ]
}
```

**Respuesta exitosa:**
```json
{
  "id": 0,
  "result": [<user_id>, "<session_token>"]
}
```

### Paso 2: Auth header para requests autenticados

```
Authorization: Session <base64(user:uid:session)>
```

**Ejemplo:**
```
user=svc_n8n, uid=<uid>, session=81fcb05e...
base64("svc_n8n:<uid>:81fcb05e...") → Authorization header
```
> El UID es dinámico (ejemplo lab: `2160`). Se obtiene del login y se cachea en `staticData.tryton` (ver `docs/03-integracion-n8n-tryton.md` §3.2).

---

## 2.3 Métodos disponibles

### Lectura de datos (search_read)

```json
{
  "id": 0,
  "method": "model.<model_name>.search_read",
  "params": [
    [<domain>],
    <offset>,
    <limit>,
    <order>,
    [<fields>],
    <context>
  ]
}
```

**Parámetros:**

| Índice | Tipo | Descripción |
|--------|------|-------------|
| 0 | Array | Dominio de búsqueda (array vacío = todos) |
| 1 | Integer | Offset (desde qué registro) |
| 2 | Integer/null | Limit (null = sin límite) |
| 3 | Array/null | Order (null = orden por defecto) |
| 4 | Array | Campos a retornar |
| 5 | Object | Contexto (idioma, moneda, etc.) |

**Ejemplo — Obtener 5 activos de informática:**
```json
{
  "id": 0,
  "method": "model.asset.search_read",
  "params": [
    [[ "asset_type_new", "in", [6, 39, 40, 48, 61, 92] ]],
    0, 5, null,
    ["id", "code", "name", "asset_state", "asset_type_new.rec_name", "actual_value", "category.rec_name", "current_owner.rec_name"],
    {}
  ]
}
```

### Filtro incremental (orquestador)

Desde 2026-09-06 el orquestador es incremental: `Get last sync` lee `MAX(finished_at) - 2h` de `tryton_snipe_run_summary` y filtra por watermark (`since=NULL` = full):

```json
{
  "id": 0,
  "method": "model.asset.search_read",
  "params": [
    [
      ["asset_type_new", "in", [6, 39, 40, 48, 61, 92]],
      ["OR", ["write_date", ">=", "2026-09-09 00:00:00"], ["create_date", ">=", "2026-09-09 00:00:00"]]
    ],
    0, null, null,
    ["id", "code", "internal_code", "name", "asset_state", "asset_type_new.rec_name", "actual_value", "category.rec_name", "company.rec_name", "current_owner.rec_name", "asset_model.rec_name"],
    {}
  ]
}
```

El flujo de titulares añade además `["current_owner", "!=", null]`. Ver `manual-implementacion.md` §9.3 y `.ai/specs/tryton-activos.md`.

### Catálogo de estados (fields_get)

```json
{
  "id": 0,
  "method": "model.asset.fields_get",
  "params": [["asset_state"], {}]
}
```
Usado por `Tryton sync snipe-IT status` para resolver el catálogo de `asset_state`.

### Lectura de registro único (read)

```json
{
  "id": 0,
  "method": "model.<model_name>.read",
  "params": [[<id>], [<fields>], {}]
}
```

### Contar registros (search + count)

```json
{
  "id": 0,
  "method": "model.<model_name>.search",
  "params": [[], 0, null, null, <count>]
}
```

---

## 2.4 Formato de respuesta

### Éxito
```json
{
  "id": 0,
  "result": [<datos>]
}
```

### Error
```json
{
  "id": 0,
  "error": ["<tipo_error>", "<mensaje>", <traceback>]
}
```

---

## 2.5 Campos especiales

### Relaciones (Many2One)
Para obtener el nombre de una relación, usar `<campo>.rec_name`:

```json
["category", "category.rec_name", "company", "company.rec_name"]
```

**Respuesta:**
```json
{
  "category": 195,
  "category.": {"id": 195, "rec_name": "1410105-VEHICULO"},
  "company": 1,
  "company.": {"id": 1, "rec_name": "GOBIERNO PROVINCIAL DEL GUAYAS"}
}
```

### Fechas
```json
{
  "__class__": "datetime",
  "year": 2025,
  "month": 1,
  "day": 5,
  "hour": 21,
  "minute": 28,
  "second": 23
}
```

### Decimales
```json
{
  "__class__": "Decimal",
  "decimal": "14783.8"
}
```

---

## 2.6 Rate limit y batching

El servidor de producción (`financieroprueba.guayas.gob.ec`) tiene un rate limit agresivo:
- No hay headers `Retry-After` o `X-RateLimit-Reset`
- El bloqueo dura largo tiempo (>15 min)
- Cada request fallido resetea el contador

**Recomendación Tryton**: Máximo 1 request cada 3 segundos (`retryOnFail 3×3s` en `Leer activos`).

**Lado Snipe-IT** (techo 120/min): los sub-workflows usan `batching batchSize:1/batchInterval:1200ms` (orquestador full ~50/min) y `retryOnFail 4×3s`. El flujo users corre a `1/600ms` (100/min). Detalle en `.ai/specs/tryton-activos.md` y `docs/04-workflows-sincronizacion.md`.

---

## 2.7 User Applications (API Keys)

Tryton soporta User Application keys, pero solo funcionan con rutas custom decoradas con `@user_application('app_name')`. El endpoint JSON-RPC estándar NO acepta bearer tokens.

Para integraciones vía JSON-RPC, usar siempre session-based auth.

---

## 2.8 Session validation

Las sesiones en Tryton no tienen un TTL definido, pero expiran por inactividad. Para validar si una sesión cacheada sigue vigente sin hacer una request pesada:

### Request
```json
{
  "id": 0,
  "method": "model.res.user.get_preferences",
  "params": [false, {}]
}
```

Headers must include `Authorization: Session <base64(user:uid:session)>`.

### Respuesta — sesión vigente
```json
{
  "id": 0,
  "result": {
    "id": 2160,
    "name": "svc_n8n",
    ...
  }
}
```

### Respuesta — sesión expirada
```json
{
  "id": 0,
  "error": ["TrytonError", "Session expired", ...]
}
```

### Patrón recomendado
1. Cachear la sesión en memoria estática
2. Al empezar, validar con `get_preferences`
3. Si expiró → hacer `common.db.login` de nuevo
4. Reintentar máximo 3 veces antes de alertar
