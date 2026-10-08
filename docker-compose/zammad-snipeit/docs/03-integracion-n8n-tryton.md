# 3. Integración Tryton → n8n

## Objetivo

Construir workflows en n8n que consumen la API JSON-RPC de Tryton usando un sub-workflow de autenticación reutilizable con caché de sesión, validación y reintentos.

---

## 3.1 Arquitectura

La integración se compone de un sub-workflow de autenticación, workflows de negocio y un orquestador:

| Workflow | Rol |
|----------|-----|
| **Tryton login** | Sub-workflow de autenticación. Se ejecuta desde otros workflows vía `Execute Workflow`. Cachea la sesión en `staticData`, la valida con `get_preferences`, y hace re-login automático si expiró. |
| **Workflows de negocio** | Sub-workflows que consumen datos de Tryton/Snipe-IT. Usan un nodo `Execute Workflow` apuntando a "Tryton login" para obtener el header de autorización. |
| **Orquestador** | Workflow manual que encadena catálogos (fase 1) y activos + titulares (fase 2), con watermark incremental (`Get last sync`). |

Los exports de los workflows viven en `flows/` (snapshots; IDs casa — en trabajo el orquestador es `3hh7DBsrq8A1rIQg` y users `yjyUYjVEaZ9UniSs`, ver `envs/n8n-workflows.{casa,trabajo}.json`):

| Archivo | Workflow | ID |
|---------|----------|----|
| `flows/tryton/Tryton login.json` | Tryton login | `Cnq2yvzVCRTKFld5` |
| `flows/flujos-dev/Tryton sync snipe-IT categories.json` | Tryton sync snipe-IT categories | `Ps2wicy3xI4n37nD` |
| `flows/flujos-dev/Tryton sync snipe-IT models.json` | Tryton sync snipe-IT models | `JODxuGjfCJ2wDobA` |
| `flows/flujos-dev/Tryton sync snipe-IT status.json` | Tryton sync snipe-IT status | `DFYH9aXY2QE6uJzl` |
| `flows/flujos-dev/Tryton sync snipe-IT assets.json` | Tryton sync snipe-IT assets (ingest batch PG) | `v6K5kipkr7UKp0fE` |
| `flows/flujos-dev/Tryton sync snipe-IT users assets.json` | Tryton sync snipe-IT users assets (titular-activo) | `Yv8AlEkGEdwzRJrJ` |
| `flows/flujos-dev/Tryton sync snipe-IT assets orchestrator.json` | Tryton sync snipe-IT assets orchestrator | `BFfvossXQY8Ck5zh` |

> **Nota:** los archivos en `flows/` son snapshots. Al modificar un workflow en n8n, hay que re-exportarlo para mantenerlos al día. Los archivos `flows/Tryton sync {categories,models,statuses,assets}.json` (sin `snipe-IT` / sin `flujos-dev/`) están eliminados; no usarlos como referencia.

---

## 3.2 Sub-workflow "Tryton login"

Archivo: `flows/tryton/Tryton login.json` (ID `Cnq2yvzVCRTKFld5`)

### Trigger

| Config | Valor |
|--------|-------|
| Node type | `Execute Workflow Trigger` |
| Nombre del nodo | `Executed by Tryton Sync Assets` |
| Input | `{ ok }` — el valor no se usa, solo dispara |

### Flujo

```
Executed by Tryton Sync Assets
      ↓
Read session (staticData.tryton)
      ↓
Some session? (IF)
   ├── SÍ ──→ Testing session (get_preferences)
   │              ↓
   │         Is working? (IF)
   │          ├── SÍ ──→ Cached session ──→ Finish
   │          └── NO ──→ Tryton login (POST common.db.login)
   └── NO ──→ Tryton login (POST common.db.login)
                  ↓
             Is success? (IF: error array length === 0)
               ├── SÍ → Save Authentication ──→ Finish (directo, token fresco)
               └── NO → Some session? (reintento sin contador)
```

Ruta de error de transporte (HTTP/red):

```
Tryton login (error de red)
      ↓
Retries 3 times (Code: contador en staticData, máx 3)
      ↓
Is not alive? (IF)
  ├── SÍ → Mail notif (POST ws.guayas.gob.ec/public/mail)
  │            ↓
  │        Stop and Error
  └── NO → Tryton login (reintento)
```

### Nodos

| Nodo | Tipo | Función |
|------|------|---------|
| `Executed by Tryton Sync Assets` | Execute Workflow Trigger | Recibe `{ ok }` |
| `Read session` | Code | Lee `$getWorkflowStaticData('global').tryton` |
| `Some session?` | IF | `$json.some_session === true` |
| `Testing session` | HTTP Request | `POST {{$env.TRYTON_URL}}/{{$env.TRYTON_DB}}/ model.res.user.get_preferences(false, {})` con headers `Authorization: {{ $json.authorization }}` + `Host: {{ $env.TRYTON_HTTP_HOST \|\| "financieroprueba.guayas.gob.ec" }}` (ver `envs/n8n.env.example` `TRYTON_HTTP_HOST`) |
| `Is working?` | IF | `$json.error` vacío? |
| `Tryton login` | HTTP Request | `POST {{$env.TRYTON_URL}}/{{$env.TRYTON_DB}}/ common.db.login` con `$env.TRYTON_USER`/`$env.TRYTON_PASS` + `Host` (`$env.TRYTON_HTTP_HOST`, ver `envs/n8n.env.example`) |
| `Is success?` | IF | `($json.error \|\| []).length === 0` |
| `Retries 3 times` | Code | Contador de reintentos en staticData (máx 3) |
| `Is not alive?` | IF | `$json.shouldStop === true` (3 intentos fallidos) |
| `Mail notif` | HTTP Request | POST a `https://ws.guayas.gob.ec/public/mail` con `$env.MAIL_*` (correo de error) |
| `Stop and Error` | Stop and Error | Termina la ejecución con error |
| `Save Authentication` | Code | Construye el token fresco y devuelve directo a `Finish` |
| `Cached session` | Set | Solo en el path de sesión cacheada vigente; output `{ authorization }` de `Read session` |
| `Finish` | NoOp | Fin del flujo |

### Output

```json
{
  "authorization": "Session c3ZjX244bjoyMTYwOjgxZmNiMDVl..."
}
```

### Código clave

**Save Authentication:**
```javascript
const [uid, session] = $json.result;
const auth = Buffer
  .from(`${$env.TRYTON_USER}:${uid}:${session}`)
  .toString('base64');

const staticData = $getWorkflowStaticData('global');
staticData.tryton = { uid, session, authorization: `Session ${auth}` };
return staticData.tryton;
```

**Read session:**
```javascript
const staticData = $getWorkflowStaticData('global');
if (!staticData.tryton) return { some_session: false };
return { some_session: true, ...staticData.tryton };
```

**Retries 3 times:**
```javascript
const staticData = $getWorkflowStaticData('global');
const MAX_RETRIES = 3;

if (staticData.retryCount >= MAX_RETRIES) {
  staticData.retryCount = 0;
  staticData.sessionHash = null;
  staticData.tryton = null;
  return { json: { shouldStop: true, reason: "Max retries reached" } };
}

staticData.retryCount = (staticData.retryCount || 0) + 1;
return { json: { shouldStop: false, retryCount: staticData.retryCount } };
```

### Comportamiento de errores (comportamiento real)

| Situación | Comportamiento |
|-----------|---------------|
| Sesión cacheada vigente | Se reusa sin hacer login |
| Sesión expirada | Re-login automático (1 request adicional) |
| Error JSON-RPC (HTTP 200 con `error` en el body) | Vuelve a `Some session?` y reintenta **sin** pasar por el contador |
| Error de transporte HTTP (red caída) | Pasa por `Retries 3 times` |
| 3 reintentos fallidos | Alerta por correo vía `Mail notif` y `Stop and Error` |

> **Notas:** no existe nodo de espera de 1 segundo entre reintentos. El contador no se reinicia tras un login exitoso (solo al llegar al máximo). La sesión vive en `staticData` global. El token fresco de `Save Authentication` va directo a `Finish`; el fallback por `||` en `Cached session` (antes `Edit Fields`) se eliminó porque devolvía la sesión vencida cacheada (401 en `Search assets`, corregido el 2026-08-27).

---

## 3.3 Cómo consumir el login desde otros workflows

En cualquier workflow que necesite datos de Tryton (orquestador, `users assets`):

1. Agregar un nodo **Execute Workflow** apuntando al workflow "Tryton login" (ID por ambiente, ver §3.1; `waitForSubWorkflow: true`)
2. El output del nodo contiene `authorization` con el header listo (`Session <base64...>`)
3. El orquestador remapea los 6 `Execute` por nombre con `scripts/n8n-remap.sh` (mapas `envs/n8n-workflows.{casa,trabajo}.json`); el push valida nombre + live-ID y se niega si no coinciden

```
[Trigger] → Execute Workflow ("Tryton login", input { ok })
                ↓
           HTTP Request (Tryton API con auth)
                ↓
           [Resto del flujo]
```

**Headers del HTTP Request (Tryton):**
```
Authorization: {{ $json.authorization }}
Host: {{ $env.TRYTON_HTTP_HOST || "financieroprueba.guayas.gob.ec" }} (definir TRYTON_HTTP_HOST en instalaciones nuevas; el fallback preserva el prod historico)
URL: {{ $env.TRYTON_URL }}/{{ $env.TRYTON_DB }}/
```

> El flujo `users assets` tiene doble trigger (`Ejecutado por el orquestador` + `Manual Trigger`) que confluyen en `Iniciar sesión en Tryton`. Detalle en `.ai/specs/tryton-activos.md` § titular-activo.

---

## 3.4 Variables de entorno

Ver valores reales en `envs/n8n.env.example`. Los secretos viven en `envs/n8n.env` local (ignorado por git). Tras cambiarlos, recrear n8n.

### Tryton JSON-RPC

| Variable | Valor (lab) | Valor (prod) |
|----------|-------------|--------------|
| `TRYTON_URL` | `http://192.168.56.102:8000` | `https://financieroprueba.guayas.gob.ec` |
| `TRYTON_DB` | `dbegoblocal` | `dbegob2bak` |
| `TRYTON_USER` | `svc_n8n` | `svc_n8n` |
| `TRYTON_PASS` | (secreto, `envs/n8n.env`) | (secreto, `envs/n8n.env`) |

### Tryton PG directo (flujo titular-activo)

| Variable | Nota |
|----------|------|
| `TRYTON_DB_HOST` / `TRYTON_DB_PORT` / `TRYTON_DB_NAME` | Conexión PG al ERP (credencial n8n `ERP dbegob2bak (lectura)`) |
| `TRYTON_DB_USER` / `TRYTON_DB_PASSWORD` | Rol de solo lectura (ver `01` §1.2b) |

Full/incremental lo decide cada flujo por watermark (`Get last sync`, `since=NULL` = full), sin variable `TRYTON_FULL_SYNC`. Ver `manual-implementacion.md` §9.3.

### Notificaciones de correo

| Variable | Valor (ejemplo, ver `n8n.env.example`) |
|----------|----------------------------------------|
| `MAIL_FROM` / `MAIL_FROM_NAME` | Remitente (ej. `notificaciones@ejemplo.local`) |
| `MAIL_TO` / `MAIL_TO_NAME` | Destinatario (ej. `usuario@ejemplo.local`) |
| `MAIL_BODY` | `Error` |
| `MAIL_TOKEN` | (secreto, `envs/n8n.env`) |

### Snipe-IT

| Variable | Nota |
|----------|------|
| `SNIPE_HOST` | Base Snipe-IT (`http://snipe-it:80` en compose) |
| `SNIPEIT_TOKEN` | (secreto; credencial n8n `Bearer Auth account` / `httpBearerAuth PipxV96bF9YxckC4`) |

### n8n

| Variable | Valor | Nota |
|----------|-------|------|
| `N8N_BLOCK_ENV_ACCESS_IN_NODE` | `false` | Requerido para acceso a `$env.` dentro de nodos |
| `N8N_RUNNERS_TASK_TIMEOUT` | `3600` | El fan-out titular-activo supera el default 300s |
| `EXECUTIONS_DATA_PRUNE` / `MAX_AGE` / `MAX_COUNT` | `true` / `168h` / `500` | Evita `execution_data` de 35 MB que congela la UI |

> **Nota:** en producción, el rate limit agresivo de Tryton puede bloquear requests frecuentes. Mantener mínimo 3 segundos entre requests (Tryton) y batching `1/1200ms` (Snipe-IT). Ver `docs/02` §2.6.

---

## 3.5 Referencia rápida (Snipe-IT, usado por los workflows de negocio)

| Endpoint Snipe-IT | Uso |
|----------|-----|
| `POST /api/v1/categories` | Crear categoría |
| `POST /api/v1/models` | Crear modelo |
| `PATCH /api/v1/models/:id` | Actualizar modelo (nombre) |
| `POST /api/v1/statuslabels` | Crear status label |
| `POST /api/v1/hardware` | Crear activo |

Detalles de cada workflow de negocio (orquestador, categories, models, status, assets, users/titular) en `docs/04-workflows-sincronizacion.md` y en el spec `.ai/specs/tryton-activos.md`. Endpoints Tryton en `docs/02-tryton-protocolo-jsonrpc.md` §2.3.
