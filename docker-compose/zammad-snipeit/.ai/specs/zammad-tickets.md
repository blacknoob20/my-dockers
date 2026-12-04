# Spec: Enriquecimiento de tickets Zammad con activos Snipe-IT (bajo demanda)

## Contexto

No existe sincronización continua Snipe-IT → Zammad (generaría duplicación:
el titular de un activo puede cambiar entre la sincronización y la creación
del ticket). En su lugar, al crear un ticket Zammad consulta el estado
**actual** en Snipe-IT y lo escribe en el ticket (fuente de verdad del
inventario en el momento correcto).

```
Nuevo Ticket → Webhook → n8n → Snipe-IT (live) → PUT ticket → Zammad
```

Ejemplo: ayer el usuario tenía Laptop HP + Monitor LG; hoy el técnico la
cambió por Laptop Dell. El ticket creado hoy refleja Laptop Dell + Monitor LG.

| Sistema    | Responsabilidad                           |
|------------|-------------------------------------------|
| **Tryton** | Fuente de verdad institucional            |
| **Snipe-IT** | Inventario y asignación actual de activos |
| **n8n**    | Integración y orquestación                |
| **Zammad** | Gestión del ticket y atención al usuario  |

---

## Arquitectura

- **Archivo:** `flows/zammad/Zammad enrich ticket assets.json`
- **Trigger:** Webhook `POST /webhook/zammad-ticket-created` (nodo
  `Zammad ticket created`, `responseMode: responseNode`).
- **Disparo en Zammad:** Trigger `Action is created` (Selective) → acción
  `Notification > Webhook`. Solo tickets nuevos: el `PUT` posterior del flujo
  es un `update` y **no** re-dispara el trigger (anti-loop por diseño).
- **Reintento del técnico (macro+tag):** Macro `Reintentar activos Snipe-IT`
  agrega `tag: snipe_enrichment_retry` + nota interna `Reintento de activos
  Snipe-IT solicitado`; Trigger separado `Action is updated` + `Tags contains one
  snipe_enrichment_retry` → mismo webhook (mismo `ticket_id`/`number`/`customer_email`).
  El flujo elimina solo ese tag antes del `PUT` (`DELETE /api/v1/tags/remove`) para
  evitar loops; si el `PUT` falla, el técnico vuelve a pulsar la macro.
- **Credenciales:** `postgres` → `pg_n8n`, `httpBearerAuth` → `bearer_snipe`
  (Snipe-IT), `httpHeaderAuth` → `zammad_header` (Zammad, header
  `Authorization: Token token=...`).
- **Variables:** `SNIPE_HOST` (`http://snipe-it:80` en red Docker),
  `ZAMMAD_HOST` (`http://zammad-nginx:8080` en red Docker). Nunca `localhost`
  desde dentro del stack (ver gotcha SNIPE_HOST en spec Tryton).
- **Auditoría:** solo `integration_sync_log`
  (`source_system='zammad'`, `entity='ticket'`, `operation='enrich_assets'`).
  Sin tabla nueva, sin cambios en `sql/init-sync-tables.sql` ni en
  `scripts/reset-sync.sh`. `Log Error` NUNCA guarda el objeto de error crudo
  (contiene `options.headers.Authorization`): solo `{message, code, status}`.
  > **Fix 2026-09-10:** el error `EAI_AGAIN` serializó el header con el token
  en `response_body` (fila 19, redactada por SQL); `Log Error` ahora
  sanitiza antes de insertar.
- **Settings:** `saveDataSuccessExecution: none` /
  `saveDataErrorExecution: all` / `saveExecutionProgress: false` /
  `executionTimeout: 3600` (alineado al resto de flujos).

### Flujo

```
Zammad ticket created (webhook)                Macro técnico retry (tag + nota)
      ↓                                               ↓ (Trigger update+tag)
Extract Ticket (Set: ticket_id / ticket_number / customer_email)
      ↓
Remove Retry Tag (DELETE /api/v1/tags/remove: snipe_enrichment_retry; no-op si no existe)
      ↓
Has Email? (IF customer_email notEmpty)
  ├─ Sí → Find Snipe User (GET /api/v1/users?email=…&limit=10)
  │           ↓
  │        Match Snipe User (Code: match exacto LOWER; duplicados → id menor)
  │           ↓
  │        Has User? (IF snipe_user_id notEmpty)
  │         ├─ Sí → Get Assigned Assets
  │         │         (GET /api/v1/hardware?assigned_to={id}&assigned_type=App\Models\User&limit=100)
  │         │           ↓
  │         │        Build Enrichment (Code: count/tags/summary/nota)
  │         └─ No → Build Empty (no user) (Code: nota según causa)
  └─ No → Build Empty (no email) (Set estático)
      ↓ (3 ramas convergen: mismo contrato)
Update Zammad Ticket (PUT /api/v1/tickets/{id}: customs + article note internal)
      ↓
Ticket Updated? (IF body.id notEmpty)
  ├─ Sí → Log Success (INSERT … RETURNING 'ok')
  └─ No → Add Error Note (PUT /tickets/{id} artículo error) → Add Retry Tag (POST /tags/add) → Log Error (INSERT … RETURNING 'error')
      ↓
Respond (JSON {ok, ticket_id, ticket_number, log_status})
```

### Nodos Code — manual de mantenimiento (clean code)

Los 3 nodos `Code` son el manual del flujo; cada uno lleva encabezado con
propósito, entradas, salida y reglas de negocio, constantes con mensajes
literales y helpers puros. No hay cambio de comportamiento (solo legibilidad):

- **Match Snipe User** (`flows/zammad/Zammad enrich ticket assets.json:134`):
  helpers `normalizeEmail` / `isSnipeFetchError` / `findExactEmailMatches` /
  `sortByIdAsc`; constante `FALLBACK_MAX_ID = 9e15`. Lêe
  `$('Extract Ticket')` + `$input.body.rows` de `Find Snipe User`, compara
  exacta `LOWER` y ante duplicados elige `id` menor.
- **Build Enrichment** (`…:224`): helpers arrow `isFetchError` / `sortByAssetTag` /
  `formatAssetBlock` / `buildAsciiTable` / `buildSummaryBlock`; constantes `MSG_FETCH_ERROR`,
  `MSG_NO_ASSETS`, `FALLBACK_MODEL/CATEGORY/STATUS/TAG/SERIAL` (`FALLBACK_CATEGORY='Categoría?'`),
  `TABLE_HEADERS=['#','MODELO','CATEGORIA','TAG','ESTADO','S/N']` y helpers `sanitizeCell`/`padCell`.
  Ordena por `asset_tag`, arma el bloque UX **4 líneas sin cabecera** para `summary`
  (`NN | categoría (modelo)` / `   tag` / `   estado` / `   S/N serial`, blank line entre
  bloques; `S/N` queda vacío si `serial='s/n'`) con `r.category.name` + `r.model.name`
  (identifica mouse/monitor/teclado/licencia/etc) y
  `note_body` como tabla ASCII **con** título `ACTIVOS SNIPE-IT (N)`, anchos `max(header, celdas)` +2, `border` `+---+`, header `| # | MODELO |…|` y filas `| 01 | … |` (celdas sanitizadas `\r/\n/\t/|→/`, `padEnd`, monospace `text/plain`, alineación perfecta); si `!body` o `0` usa las notas del §Casos.
- **Remove Retry Tag** (`…:480`, `HTTP` `DELETE /api/v1/tags/remove` con `httpHeaderAuth zammad_header`): body `{"item":"snipe_enrichment_retry","object":"Ticket","o_id":ticket_id}`; elimina solo ese tag antes del `PUT` (no-op si no existe, conserva otros tags), `retryOnFail 3`, `onError: continueErrorOutput` → `Remove Retry Failed` (`NoOp` puente visual) → `Log Remove Error` (Postgres) para que el técnico vea el tag persistir en el Overview cuando falla la credencial; al estar justo tras `Extract Ticket` no sobrescribe datos de `Build_*` y evita loop con `Tags contains one`.
- **Add Error Note / Add Retry Tag** (`…:1920/2000`): en rama `Ticket Updated?` false (`PUT` falló) añaden nota interna `⚠ El reintento de activos Snipe-IT falló` (`PUT /api/v1/tickets/{id}` con `article` interno) y re-agregan `snipe_enrichment_retry` (`POST /api/v1/tags/add`); ambos `onError: continueRegularOutput` (best-effort) antes de `Log Error`, para que el técnico vea el fallo en el ticket y en el Overview de tags.
- **Log Remove Error** (`…:880`): en rama `Remove Retry Tag` error (`onError: continueErrorOutput` → `Remove Retry Failed` puente visual) registra `401 Can't find User for Token` en `integration_sync_log` y responde al webhook; el tag `snipe_enrichment_retry` permanece visible en el ticket/Overview como señal de fallo de credencial.
- **Build Empty (no user)** (`…:278`): constante `MSG_SNIPE_FETCH_ERROR` y
  helper `buildMissingUserNote(email)`. Lee solo `Match Snipe User`
  (siempre ejecutado en su rama); si `snipe_error` nota de reintento, si no
  `Snipe-IT no tiene usuario con email …`; siempre `count 0 / vacíos`.

> **Refactor 2026-09-14 (clean code):** reescritura solo legibilidad, verificado
> con harness: duplicados id menor, sin match, error red/API, body sin rows,
> tags desordenados, 4 activos reales, fallbacks `Modelo?/Categoría?/Estado?/s/n` y 0
> activos. Comportamiento y literales idénticos; no requiere push funcional
> (mismo `versionId` salvo que se re-exporte).

> **Fix 2026-09-14 (categoría):** `Build Enrichment` añade 2ª línea `r.category.name` por activo
> (5 líneas/bloque) para identificar tipo real (mouse/monitor/teclado/licencia/etc).
> Antes solo mostraba modelo/tag/estado/serial y no se distinguía qué era el activo.
> Verificado con `/api/v1/hardware` live: `category.name` (ej. `EQUIPO DE PROYECCION`, `CPU`, `MOUSE`);
> fallback `Categoría?` si ausente. Ejemplo actualizado abajo.

> **Fix 2026-10-05 (formato summary 4 líneas, sync docs):** el snapshot vivo de n8n escribía
> `snipe_asset_summary` en formato compacto de 4 líneas **sin cabecera**
> (`NN | categoría (modelo)` / `   tag` / `   estado` / `   S/N serial`, `S/N` vacío si `s/n`)
> desde el 2026-09-16 por una edición en la UI nunca exportada, mientras este spec y los docs
> describían el bloque de 5 líneas con cabecera `ACTIVOS SNIPE-IT (N)` + `----`. Decisión
> 2026-10-05 (usuario): **se mantiene el formato 4 líneas vigente** y se sincronizan spec/docs/
> checklist; la cabecera `ACTIVOS SNIPE-IT (N)` queda **solo en la nota interna (tabla ASCII)**.
> Verificado end-to-end el 2026-10-05 con ticket `72019` (77 activos): `count/tags/summary` +
> nota ASCII con título correcto.

### Contrato de enriquecimiento

| Campo Zammad         | Tipo     | Origen |
|----------------------|----------|--------|
| `snipe_asset_count`  | integer  | `rows.length` de `/hardware` |
| `snipe_asset_tags`   | textarea | `asset_tag` unidos por `, ` |
| `snipe_asset_summary`| textarea | Bloque UX **4 líneas, sin cabecera**: N bloques `NN \| categoría (modelo)` / `   tag` / `   estado` / `   S/N serial` separados por línea en blanco (orden por `asset_tag`, `NN` 01.., categoría=`r.category.name`, modelo=`r.model.name`, estado=`status_label.name` original, `S/N` vacío si `serial='s/n'`); vacío si `N=0` |
| artículo             | note     | `type: note`, `internal: true`, `sender: Agent`, `content_type: text/plain` — body = tabla ASCII `ACTIVOS SNIPE-IT (N)` + `+---+`/`| # | MODELO | CATEGORIA | TAG | ESTADO | S/N |`/`+---+` + N filas `| 01 | modelo | categoría | tag | estado | serial |` (orden por `asset_tag`, anchos `max(header, celdas)` +2, celdas sanitizadas sin `\r/\n/\t/|`, `padEnd`, monospace, alineación perfecta) o nota explicativa si `N=0`/`error` |

Provisionados una sola vez por instancia con
`scripts/zammad-ticket-objects.sh` (API Object Manager + migraciones +
reinicio obligatorio de workers). Ver `docs/05-integracion-zammad-snipeit.md`.

### Casos

| Caso | Comportamiento |
|------|----------------|
| Usuario con N activos | `snipe_asset_count=N`, `tags` con N, `summary`=bloque UX 4 líneas sin cabecera `NN \| categoría (modelo)`/`   tag`/`   estado`/`   S/N serial` (01.., orden `asset_tag`, blank line entre bloques, categoría=`r.category.name` identifica mouse/monitor/etc, `S/N` vacío si `s/n`, datos reales Snipe-IT sin conversión) + nota interna tabla ASCII `ACTIVOS SNIPE-IT (N)` + `+---+`/`| # | MODELO | CATEGORIA | TAG | ESTADO | S/N |`/`+---+`/`| 01 | modelo | categoría | tag | estado | serial |` (anchos dinámicos `max(header, celdas)` +2, `padEnd`, sanitizada, alineación perfecta) |
| Usuario sin activos | `0` / vacíos + nota "Snipe-IT no reporta activos asignados…" |
| Email sin match en Snipe-IT | `0` / vacíos + nota "Snipe-IT no tiene usuario con email …" |
| Webhook sin email | `0` / vacíos + nota "Webhook sin email de cliente…" |
| Fallo red/API Snipe-IT | Degrada a nota de error (no tumba la ejecución); si el `PUT` falla, `Log Error` + `ok: false` al webhook (Zammad reintenta hasta 4 veces) |
| Email duplicado en Snipe-IT | Gana el id menor (mismo criterio que `Bulk Save Users`, fix 2026-09-03) |
| >100 activos por usuario | Truncado a 100 (`limit=100`); documentar si aparece el caso |

> **Formato vigente 2026-10-05 (UX 4 líneas sin cabecera, datos reales) — `snipe_asset_summary`:** una línea por dato, sin etiquetas largas, valores originales Snipe-IT, `NN | categoría (modelo)` en la 1ª línea. Ejemplo con 2 activos reales (`r.category.name`, `r.model.name`, `r.asset_tag`, `r.status_label.name`, `r.serial`):
> ```
> 01 | EQUIPO DE PROYECCION (POWERLITE118)
>    1410107-000650
>    good: Bueno
>    S/N 
>
> 02 | CPU (DELL-OPTIPLEX)
>    1410107-000651
>    good: Bueno
>    S/N 12345
> ```
> Categoría = `r.category.name` (ej. `MOUSE`, `MONITOR`, `TECLADO`, `SOFTWARE`, `CPU`, `EQUIPO DE PROYECCION`) y modelo = `r.model.name` entre paréntesis; identifica qué es el activo.
> Estado y S/N son los registrados en Snipe-IT (no convertidos a `OK`/`MAL`); `S/N` va vacío si `serial='s/n'`. Sin cabecera `ACTIVOS SNIPE-IT (N)` en el summary (esa vive solo en la nota ASCII). Ver `Build Enrichment` en snapshot.
> *Histórico: hasta 2026-09-16 el summary usaba cabecera `ACTIVOS SNIPE-IT (N)` + `--------------------` y bloque de 5 líneas (`NN modelo` / `   categoría` / …); fixtures antiguos (`72006`, `72003`, ticket 14) conservan ese formato. Ver Fix 2026-10-05 arriba.*

> **Formato 2026-09-15 (tabla ASCII, `note_body`):** solo la nota interna usa tabla ASCII con alineación perfecta (`text/plain` monospace). Anchos = `max(header, celdas)` +2, bordes `+---+`, celdas sanitizadas sin `\r/\n/\t/|→/` y `padEnd`. `snipe_asset_summary` conserva su bloque UX (hoy 4 líneas sin cabecera, ver Fix 2026-10-05). Ejemplo 2 activos:
> ```
> ACTIVOS SNIPE-IT (2)
> +----+---------------+----------------------+---------------+-------------+--------+
> | #  | MODELO        | CATEGORIA            | TAG           | ESTADO      | S/N    |
> +----+---------------+----------------------+---------------+-------------+--------+
> | 01 | POWERLITE118  | EQUIPO DE PROYECCION | 1410107-000650| good: Bueno | s/n    |
> | 02 | DELL-OPTIPLEX | CPU                  | 1410107-000651| good: Bueno | 12345  |
> +----+---------------+----------------------+---------------+-------------+--------+
> ```
> Alineación garantizada en texto generado; el wrap visual de Zammad no rompe columnas si el panel es estrecho (monospace). Ver `buildAsciiTable` en snapshot.

> **Fix 2026-09-15 (tabla ASCII nota):** `Build Enrichment` separa `summary` (bloque 5 líneas) de `note` (tabla ASCII); añadidos `TABLE_HEADERS`, `sanitizeCell`/`padCell`/`buildAsciiTable`; fallbacks y orden `asset_tag` intactos. Perfecta alineación por cálculo dinámico de anchos; sin columnas torcidas con textos largos/acentos/pipes/saltos.

### Reglas de expresiones (gotchas heredados)

- El nodo webhook de n8n envuelve el payload HTTP en `$json.body`
  (`{headers, params, query, body, webhookUrl}`): `Extract Ticket` debe leer
  `$json.body?.ticket_id` (con fallback a `$json.ticket_id` por si el item
  llega sin envolver). > **Fix 2026-09-10:** las expresiones leían solo
  `$json.ticket?.id ?? $json.ticket_id`; el smoke test llegaba con body
  correcto pero `Extract` salía `{ticket_id: 0, customer_email: ""}`, el flujo
  tomaba la rama "sin email" y el `PUT` iba a `/tickets/0` (verificado en
  `execution_data` exec 1833 + `integration_sync_log` ids 15-16).
- Todo nodo HTTP `POST/PUT/PATCH` debe llevar `"sendBody": true`: sin esa
  llave n8n ignora `specifyBody/jsonBody` y envía cuerpo vacío (Zammad
  responde 200 sin cambios → `ok:true` engañoso). > **Fix 2026-09-10:**
  `Update Zammad Ticket` era el único POST/PUT/PATCH del repo sin `sendBody`;
  Rails mostraba `Parameters: {"id" => "3"}` pese al 200. Verificado por
  barrido de `flows/*/*.json`.
- Nunca referenciar `$('Nodo')` de una rama no ejecutada: `Build Empty (no email)`
  es `Set` estático y `Build Empty (no user)` solo lee `Match Snipe User`
  (siempre ejecutado en su rama).
- `assigned_type` va URL-encodeado (`App%5CModels%5CUser`) para no pelear con
  el escapado JSON/expresiones.
- `Ticket Updated?` lee `$json.body?.id` (Zammad devuelve el ticket directo,
  sin wrapper `{status}` como Snipe-IT).

---

## Maestros de Mesa de Servicios (prioridades, SLAs y catálogo)

Fuente de verdad: BD **Zammad de desarrollo** `dbzammad` en `10.100.2.230:9440`
(credenciales `TRYTON_DB_*` en `envs/zammad-db.env`; pese al prefijo `TRYTON_`,
es una BD Zammad, no Tryton). Sincronizada a Zammad local el **2026-11-27**
mediante `rails runner` en `zammad-railsserver` (no por API: el
`ZAMMAD_TOKEN_PROV` de `envs/n8n.env` no es válido en local).

### Prioridades y SLAs

| id | Prioridad | 1.ª respuesta | Solución | `default_create` |
|----|-----------|---------------|----------|------------------|
| 1 | `P4 - Baja` | 120 min | 1440 min | no |
| 2 | `P3 - Media` | 60 min | 480 min | **sí** |
| 3 | `P2 - Alta` | 30 min | 240 min | no |
| 4 | `P1 - Crítica` | 15 min | 120 min | no |

Los IDs se preservaron al renombrar las prioridades por defecto de Zammad
(`1 low`/`2 normal`/`3 high`) para no alterar el significado de los tickets
existentes (18 en local) y para que las condiciones `ticket.priority_id` 1-4
de los SLAs sigan válidas. Los 4 SLAs usan el calendario id 1
`Horario DTICS - Prefectura del Guayas` (`America/Guayaquil`, lun-vie
08:00-16:30, 11 feriados de 2026).

### Campos custom del ticket (Object Manager)

| Nombre interno | Tipo | Detalle |
|----------------|------|---------|
| `servicio_catalogo` | select | 15 servicios P1-P4; `create_middle` visible y obligatorio para cliente |
| `area_departamento` | input | texto hasta 150 caracteres |
| `activo_afectado` | input | texto hasta 100 caracteres |
| `csat` | select | 5 opciones (`1` a `5`) |
| `csat_token` | input | Token SHA-256 (64 hex) del enlace de encuesta; `maxlength: 128`, `screens: {}` (oculto en toda UI, solo API/trigger). Emitido por el flujo `Zammad CSAT token issuer` (2026-12-02) |

Creados con `ObjectManager::Attribute.add` + `migration_execute` y seguidos
del reinicio de `zammad-railsserver`, `zammad-scheduler` y `zammad-websocket`.
Los grupos y la derivación automática servicio → área/prioridad **no** están
incluidos: quedan para otra tarea. Espejo operativo en `docs/04` §4.9 y
`docs/05` §5.5b.

---

## Operación de Mesa de Servicios en local (2026-11-27)

Segunda fase de sincronización desde `dbzammad`: objetos operativos que dan
sentido a los maestros anteriores. Aplicados con `rails runner` y los modelos
de Rails (`Group`, `User`, `Trigger`, `TextModule`, `Job`), reescribiendo los
IDs de dev a los IDs locales.

| Objeto | Estado en local |
|--------|-----------------|
| Grupos | Soporte Técnico (2), Infraestructura (3), N3 retirado (4, inactivo), Proyectos (5), Telecomunicaciones (6): los IDs coinciden con dev |
| Usuarios | 7 responsables de escalamiento con los emails de dev (ids locales 16-22, rol Agent+Customer); 18 membrésias replicadas; `svc.n8n@…` (dev) mapeado a `svc-n8n@…` (local) |
| Triggers | 7 nuevos: acuse de recibo, auto-prioridad P1-P4 según `servicio_catalogo`, CSAT al cierre, derivación a Infraestructura/Telecomunicaciones |
| Módulos de texto | 8 respuestas predefinidas de dev |
| Jobs | 32 reglas de escalamiento activas (4 áreas × 4 prioridades × 50 %/75 %): nota interna + tag `escalado_50`/`escalado_75` + email al responsable, subdirección y dirección (P1) |
| Correo | `email_addresses` de prueba `notificaciones@zammad.local` vinculado al canal activo, `notification_sender` de prueba, `fqdn=localhost:8000`, `http_type=http` |

Verificación: los triggers asignan `inc_infra_critica` → P1 + Infraestructura,
`inc_seguridad` → P1 + Telecomunicaciones, `falla_equipo` → P2 y
`consulta_tecnica` → P4. Los 32 jobs tienen grupo, prioridad, tag y
destinatarios correctamente mapeados a los usuarios locales.

**Setting de grupo aplicado (Fix 2026-11-27):** `customer_ticket_create_group_ids =
['2']` (id 115 en `settings`). El selector de grupo del formulario de cliente
queda restringido a Soporte Técnico (`Group.customer_create_groups_with_parent_ids =
[2]`). **Fix 2026-11-27 (adicional):** `form_ticket_create_group_id = 2`, de modo
que el formulario de cliente crea directamente en Soporte Técnico (en dev este
setting era `1`/Users; cambio deliberado en local). Verificado: ticket con
`falla_equipo` → P2 Alta + Soporte Técnico; `inc_infra_critica` → P1 Crítica +
Infraestructura (el trigger sobrescribe el grupo).

**Política de correos de prueba (Fix 2026-11-30):** 12 usuarios locales
(ids 6, 11, 12, 14 y 16-22) comparten `blacknoob20@gmail.com` como casilla de
prueba; el usuario sistema id 1 se restauró a email `-`. Los 32 jobs guardan
destinatarios como `userid_16…22` (no emails literales), por lo que no hubo que
modificarlos: los avisos llegan a la casilla compartida. Efecto aceptado de la
casilla única: `User.find_by(email: 'blacknoob20@gmail.com')` resuelve al id 16.

**Emisor y canal CSAT (Fix 2026-11-30):** `email_addresses.id=1` es
`blacknoob20+notificaciones@gmail.com` (alias `+` de Gmail, misma bandeja),
vinculada al canal SMTP activo `smtp.gmail.com:587` con STARTTLS; los 6 grupos
tienen `email_address_id=1` y `notification_sender` apunta al mismo alias. El
alias es obligatorio: Zammad descarta la notificación si el destinatario es
también una dirección del sistema (`EmailAddress.exists?`), por lo que emisor y
cliente no pueden ser exactamente el mismo correo. Certificado el 2026-11-30:
ticket `72028` cerrado → artículo público de encuesta generado y log del
scheduler `Send email to: 'blacknoob20@gmail.com'`, sin `failed_emails`.

Tampoco se crearon los ~25 agentes de dev que no son responsables de
escalamiento: las membrésias se limitan a los 7 responsables, los 2 usuarios
locales solapados y la cuenta de integración. El canal de correo local es de
prueba (`sendmail` / host de ejemplo) y los enlaces apuntan a `localhost:8000`.

---

## Encuesta CSAT con formulario n8n (2026-11-30; token expirable 2026-12-02)

El correo de la encuesta del trigger id 11 incluye un enlace a un formulario
público de n8n (`http://localhost:5678/form/csat`) con `ticket_id` y `token`
como query params. **El token es un SHA-256 expirable (7 días), no un secreto
estático**: `token = sha256("<ticket_id>.<created_at>.<CSAT_SECRET>")`,
derivado y guardado en el campo custom `csat_token` al crear el ticket.

### Emisión del token (flujo `Zammad CSAT token issuer`)

- **Snapshot:** `flows/zammad/Zammad CSAT token issuer.json`
  (id local `3ICXXHrPStE4UKDQ`).
- **Disparo en Zammad:** webhook `webhooks.id=2`
  (`POST http://n8n:5678/webhook/csat-token-issuer`, `customized_payload`
  con `{"ticket_id": "#{ticket.id}", "created_at": "#{ticket.created_at}"}`)
  ejecutado por dos triggers:
  - **Emitir token CSAT** (id 14): `ticket.action is create`.
  - **Reparar token CSAT** (id 15): `ticket.action is update` +
    `ticket.csat_token is ''` (Zammad **no** soporta `is set`/`not set` en
    selectores de ticket; `is ''` evalúa "vacío **o** NULL"). El issuer es
    idempotente (misma entrada → mismo hash), así que el reintento no
    duplica nada.
- **Nodos:** Webhook → HTTP `PUT /api/v1/tickets/{id}` con
  `csat_token = ($json.body.ticket_id + '.' + $json.body.created_at + '.' +
  $env.CSAT_SECRET).hash('sha256')`. Zammad interpola `created_at` como
  `2026-12-02 20:39:35 UTC` (sin microsegundos, sufijo ` UTC`) — ese string
  exacto entra en el hash.

### Flujo survey (9 nodos, con Form Ending dinámico)

**Zammad CSAT survey** (id `wu8Kxou0m3t08yOd`; snapshot
`flows/zammad/Zammad CSAT survey.json`):

1. **On CSAT submission** (Form Trigger): radio `csat` con 5 opciones con
   estrellas (`★★★★★` … `★☆☆☆☆`), más campos ocultos `ticket_id` y `token`.
   n8n no tiene widget de estrellas nativo: se simula con radio buttons.
   Al conectar un nodo **Form** (Form Ending) aguas abajo, el POST del
   formulario responde `formWaitingUrl` y el navegador espera en
   `/form-waiting` hasta que el workflow rutea — el mensaje final lo decide
   el Form Ending, no el trigger. (El nodo **Respond to Webhook** no está
   soportado con el Form Trigger: da 500 `The "Respond to Webhook" node is
   not supported in workflows initiated by the "n8n Form Trigger"`; y
   `responseMode: lastNode` solo retrasa la respuesta, el texto sigue
   estático.)
2. **Check form input** (Code): valida formatos — `ticket_id` numérico,
   `csat` con dígito 1-5, `token` `^[0-9a-f]{64}$` — y devuelve un
   **outcome** `{ok: true, ...}` o `{ok: false, caso, titulo, mensaje}` en
   vez de lanzar (para que el Form Ending pueda mostrar el mensaje).
3. **Get ticket** (HTTP GET `/api/v1/tickets/{id}`): trae el estado real
   (`csat_token`, `csat`, `state_id`, `close_at`) con la credencial
   `httpHeaderAuth` (`Zammad Header Auth`).
   `onError: continueRegularOutput` — si la API falla no mata el workflow
   (Validate lo detecta y muestra "No se pudo verificar el ticket").
4. **Validate and prepare** (Code): propaga el outcome si el formato era
   inválido; si la respuesta no es un ticket válido → outcome
   `no_verificable`. Luego 5 checks, en este orden, cada uno con su
   `{caso, titulo, mensaje}`:
   1. `csat_token` emitido → `token_no_emitido`;
   2. token del formulario == token almacenado (comparación por XOR
      carácter a carácter, sin `===` — timing-attack-safe) →
      `token_invalido`;
   3. `csat` del ticket aún vacío → `ya_evaluado` (incluye la calificación
      con estrellas y la fecha de cierre reales);
   4. `state_id == 4` → `no_cerrado`;
   5. `now < close_at + 7 días` (tolerancia −5 min) → `expirado`.
   Si todo pasa → outcome `ok` con `titulo: '¡Gracias!'`.
5. **¿Valoración válida?** (IF sobre `$json.ok`): `true` → rama de
   guardado; `false` → directo al Form Ending.
6. **Reopen and save CSAT** (HTTP PUT `/api/v1/tickets/{id}`):
   `{"state_id": 2, "csat": "<rating>"}`. Zammad rechaza cualquier PUT sobre
   un ticket cerrado (`Cannot follow-up on a closed ticket`).
7. **Tag CSAT** (HTTP POST `/api/v1/tags/add`):
   `{"object":"Ticket","o_id":<id>,"item":"csat_respondido"}`. El trigger CSAT
   lleva la condición `ticket.tags contains one not: csat_respondido`, así que
   al cerrar no se reenvía la encuesta.
8. **Close ticket** (HTTP PUT): `{"state_id": 4}`.
9. **Form Ending** (nodo `Form`, operación `completion`): pantalla final
   con `completionTitle`/`completionMessage` dinámicos
   (`={{ $('Validate and prepare').first().json.titulo|mensaje }}`) y el
   mismo `customCss` DTICS del trigger. Ambas ramas convergen aquí.

Mensajes por caso:

| `caso` | Título | Mensaje |
|--------|--------|---------|
| `ok` | ¡Gracias! | Su valoración fue registrada. |
| `ya_evaluado` | Este ticket ya fue evaluado | Calificación: 5 - Muy satisfecho ★★★★★ (2 dic 2026). No se registró una nueva valoración. |
| `token_invalido` | Enlace no válido | El enlace de la encuesta no es válido o ya no corresponde a este ticket. |
| `token_no_emitido` | Enlace no disponible | Este ticket no tiene un enlace de encuesta activo. Contacte a la Mesa de Servicios. |
| `expirado` | El enlace expiró | El plazo de 7 días desde el cierre del ticket finalizó. |
| `no_cerrado` | Todavía no se puede valorar | El ticket debe estar cerrado para poder valorarlo. Intente de nuevo más tarde. |
| `formato_invalido` | Enlace no válido / Falta la calificación | Verifique el correo / seleccione una calificación. |
| `no_verificable` | No se pudo verificar el ticket | No fue posible consultar el ticket en este momento. Intente de nuevo más tarde. |

### Condición del trigger de correo (id 11)

`ticket.state_id is 4` + `ticket.tags contains one not csat_respondido` +
**`ticket.csat_token is not ''`** (si el issuer estaba caído al crear el
ticket, no se envía un enlace inválido; el trigger 15 lo repara en la
próxima actualización). El body usa `token=#{ticket.csat_token}`.

### Casos borde

- n8n caído al crear el ticket → sin `csat_token` → el correo no sale
  (condición `is not ''`); al recuperarse, cualquier update del ticket
  dispara el trigger 15 y emite el token (idempotente).
- Tickets antiguos con `csat_token` NULL → sus correos dejan de validar
  (el link viejo con token estático ya no existe); reenviar la encuesta
  desde la UI del ticket si hace falta.
- `close_at` modificado manualmente → el expiry se recalcula desde el
  `close_at` vigente (no desde la emisión).

Variables en `envs/n8n.env` (ignorado por git): `CSAT_SECRET` (solo lo
usa el issuer) y `N8N_BLOCK_ENV_ACCESS_IN_NODE=false` (obligatorio para
`$env`). El token Zammad **no** es una variable de entorno desde
2026-12-04: se guarda como credencial n8n de tipo `httpHeaderAuth`
(`Zammad Header Auth`, `Authorization: Token token=…`) y los 5 nodos HTTP
(issuer y survey) la usan con `authentication: genericCredentialType`. El
token debe crearse con `preferences: {permission: ['ticket.agent']}` y
pertenecer a un usuario con acceso a todos los grupos (`svc-n8n`): un token
con preferencias vacías o de un usuario sin membresía en el grupo devuelve
422.

Certificado local 2026-12-02 (token): ticket 39 → token 64 hex emitido en
el crear → correo con enlace correcto → submit con `5 - Muy satisfecho` →
`csat=5`, re-cerrado; derivación `sha256(id.created_at.secret)` MATCH.
Certificado local 2026-12-03 (Form Ending): 6 escenarios con el mensaje
final correcto — re-submit → *"Este ticket ya fue evaluado (calificación 5
…)"*, token alterado → *"Enlace no válido"*, `close_at` −8 días → *"El
enlace expiró"*, ticket abierto → *"Todavía no se puede valorar"*,
formato inválido → *"Enlace no válido"*, valoración nueva → *"¡Gracias!"*
con `csat=5` y re-cerrado (ticket 41). Certificado previo: ticket 72029
(id 33) con token estático (2026-11-30).

---

## Usuarios de servicio y tokens

| Usuario | Email | Rol | Token | Uso |
|---------|-------|-----|-------|-----|
| `svc-n8n` | `svc-n8n@guayas.gob.ec` | Agente (RW en los grupos) | `ZAMMAD_TOKEN` (nivel Agent) | Runtime del webhook |
| `svc-zammad-prov` | `svc-zammad-prov@guayas.gob.ec` | Administrar | `ZAMMAD_TOKEN_PROV` (nivel Admin) | Solo `zammad-ticket-objects.sh`, una vez; luego desactivar/archivar |

Header API Zammad: `Authorization: Token token=<TOKEN>`.

---

## Errores conocidos

| Caso | Comportamiento actual |
|------|----------------------|
| `ZAMMAD_HOST=localhost` dentro del stack | Igual que el gotcha `SNIPE_HOST`: usar `http://zammad-nginx:8080` |
| Webhook Zammad inalcanzable | Zammad reintenta hasta 4 veces con la prioridad de los triggers de email |
| `PUT` con campo custom inexistente | El flujo falla en `Ticket Updated?` → `Log Error`; ejecutar primero `zammad-ticket-objects.sh --check` |
| Credencial `httpHeaderAuth` con sentinela `ZAMMAD_HEADER_PENDIENTE` | Snapshot sin remapear: crear la credencial Header Auth en cada n8n, anotar IDs en `envs/n8n-creds.{casa,trabajo}.json` (locales, ignorados) y re-ejecutar `n8n-remap.sh` v1.3.0+ |
| Comentario inline en `envs/n8n.env` pega el valor con `cut -d= -f2-` | `ZAMMAD_TOKEN=abc # comentario` → el script leía `abc # comentario` → 401 `Can't find User for Token`. > **Fix 2026-09-10:** `zammad-ticket-objects.sh` (y cualquier lector) usa `cut -d' ' -f1` tras el `cut -d=`; compose sí recorta el comentario (verificado len 64 en contenedor). Comparación por hash md5 contra `tokens` confirmó el match sin exponer secretos. |
| Crear ticket con customer inexistente | `POST /api/v1/tickets` con email no registrado → 422 `No lookup value found for 'customer'`. > **Fix 2026-09-10:** en el test se usa un customer existente (`svc-n8n@guayas.gob.ec`); en el flujo real el customer siempre existe (es quien crea el ticket). |
| `PUT` falla con `{"code":"ERR_INVALID_HTTP_TOKEN"}` | Credencial Header Auth mal formada. Caso real 2026-09-10: campo **Name** = `Zammad ticket auth` (los espacios hacen inválido el header name y Node lanza antes de enviar) y **Value** = `=<token>` (sin prefijo `Token token=`; tras corregir el Name habría dado 401). > **Fix 2026-09-10:** Name `Authorization`, Value `Token token=<token>`; no es 401/403. Diagnóstico por hash contra `envs/n8n.env` sin exponer secretos (`n8n export:credentials --decrypted`). |
| Push del flujo a casa falla (`no hay acceso a docker-postgres-1`) | `n8n-remap.sh` < v1.3.1 fijaba el contenedor del compose Linux; en Mac lab el postgres de n8n es `dbs-postgres`. > **Fix 2026-09-15 (v1.3.1):** auto-detección (`--db-cont` > `N8N_DB_CONT` > auto) + aviso si el mapa destino no define `zammad_header`; requiere claves `zammad`/`zammad_header` en los mapas locales (paso 2 de `docs/05` §5.6). |
| Reintento no dispara / tag solo no es update | `ticket.tags` solo con `add` no cuenta como `Action is updated`; el Trigger `Reintentar activos Snipe-IT` (`Tags contains one`) no dispararía. > **Fix 2026-09-16:** Macro lleva 2 acciones: `Tags add` + nota interna `Reintento de activos Snipe-IT solicitado` (la creación de artículo sí es update). El flujo elimina solo ese tag antes del `PUT` (`DELETE /api/v1/tags/remove`) para evitar loop; si el `PUT` falla, la macro se vuelve a pulsar. Ver sección Reintento. |
| Reintento fallido sin feedback | `PUT` fallido por credencial/validación dejaba solo `Log Error` en n8n/Postgres sin señal en Zammad. > **Fix 2026-09-17:** rama `Ticket Updated?` false añade `Add Error Note` (`PUT` nota interna `Activos Snipe-IT (error)`) + `Add Retry Tag` (`POST /tags/add` re-marca `snipe_enrichment_retry`) antes de `Log Error`; ambos `onError continue` y visibles en ticket/Overview. |
| `ZAMMAD_TOKEN_PROV` de `envs/n8n.env` usado en Zammad local | API responde `Can't find User for Token`: el token pertenece a otra instancia (no es un problema de comentario inline). > **Fix 2026-11-27:** provisionar maestros con `rails runner` en el contenedor; si se necesita verificación por API, crear un token admin temporal (`preferences: {permission: ['admin']}`) y borrarlo al terminar. |
| `ObjectManager::Attribute.add` desde `rails runner` | Falla `Validation failed: Created by must exist, Updated by must exist`: no hay `User.current` en el runner. > **Fix 2026-11-27:** pasar `created_by_id`/`updated_by_id` explícitos (actor id 1), ejecutar `ObjectManager::Attribute.migration_execute` y reiniciar railsserver/scheduler/websocket. |
| Prioridades renombradas con SLAs existentes | Crear P1-P4 con IDs nuevos deja sin efecto las condiciones `ticket.priority_id` 1-4 de los SLAs y cambia el significado de tickets existentes. > **Fix 2026-11-27:** renombrar preservando IDs 1-4 y ajustar `ticket_priorities_id_seq`; ver sección "Maestros de Mesa de Servicios". |
| Trigger de derivación con `ticket.group_id.value` como array | Al disparar, Rails fallaba `Validation failed: Group can't be blank`. > **Fix 2026-11-27:** el perform de dev guarda el grupo como **escalar** (`value: '3'`); al re-mapear IDs hay que preservar el tipo (array solo si el original era array). Verificado: P1 → Infraestructura / Telecomunicaciones. |
| `EmailAddress` creado sin canal | Queda `active=false` automáticamente por `check_if_channel_exists_set_inactive`. > **Fix 2026-11-27:** vincular `channel_id` al canal `Email::Notification` activo; `notification_sender` apunta a la dirección de prueba. |
| Verificación de triggers desde `rails runner` | Crear tickets con `Ticket.create!` no dispara los triggers (los ejecuta el dispatcher de transacciones). > **Fix 2026-11-27:** invocar `Transaction::Trigger.new(item).perform` con `changes` o probar por API/UI; verificado con 4 tickets de prueba (luego borrados). |
| Destinatarios de escalamiento por ID | Los jobs de dev usan `userid_3`, `userid_633`, etc.; esos IDs son otros usuarios en local (`userid_13` era Pablo Tapia en dev y Cristian Guerrero en local). > **Fix 2026-11-27:** mapear por email a los 7 usuarios creados y reescribir los `userid_` de los 32 jobs; verificado contra dev. |
| Correos de prueba compartidos | 12 usuarios comparten `blacknoob20@gmail.com`, por lo que `User.find_by(email:)` es ambiguo. > **Fix 2026-11-27:** decisión aceptada para el lab; usuario sistema id 1 restaurado a email `-`; verificado que la resolución cae en id 16 y que los jobs (userid_) no necesitan cambios. |
| Trigger CSAT no crea el artículo aunque está activo | Dos causas: (a) `groups.email_address_id` en `NULL` → `from_email_address` es nil; (b) emisor y destinatario con el mismo email → `EmailAddress.exists?(recipient)` lo descarta como auto-notificación. > **Fix 2026-11-30:** los 6 grupos apuntan a `email_addresses.id=1`, canal SMTP activo y emisor `blacknoob20+notificaciones@gmail.com` (alias `+`), cliente `blacknoob20@gmail.com`. Certificado con ticket 72028. |
| `notification_sender` no aparece en Administración → Settings | El setting tiene `frontend=false` (area `Email::Base`). > **Fix 2026-11-30:** cambiarlo solo con `Setting.set(...)` / Rails runner; no es editable en UI y no es la fuente del `from` del trigger CSAT (ese sale del grupo). |
| PUT de Zammad sobre ticket cerrado | `422 Cannot follow-up on a closed ticket`. > **Fix 2026-11-30:** el flujo CSAT reabre (`state_id=2`), guarda `csat`, agrega el tag `csat_respondido` vía `/api/v1/tags/add` y cierra (`state_id=4`); el trigger excluye el tag y no reenvía la encuesta. |
| Token de n8n sin permisos explícitos | Token con `preferences: {}` (o de usuario sin acceso al grupo) da 422 aunque el usuario sea Admin/Agent. > **Fix 2026-11-30:** crear token con `permission: ['ticket.agent']` para `svc-n8n` (miembro de todos los grupos) y usarlo en la credencial `httpHeaderAuth` (`Zammad Header Auth`). |
| Form Trigger de n8n: campos no llegan al Code | `formFields` es fixedCollection (`{values:[...]}`), los campos se envían como `field-<índice>` y el valor de un radio debe ser un array JSON (`["5 - Muy satisfecho ★★★★★"]`). > **Fix 2026-11-30:** corregido en el flujo; verificado con POST multipart. |
| Form URL 404 tras importar workflow por CLI | n8n no registra el webhook hasta reiniciar el proceso. > **Fix 2026-11-30:** `docker compose restart n8n` después de `n8n import:workflow` + `publish:workflow`. |
| Nodo **Respond to Webhook** conectado al Form Trigger | El submit devuelve 500 `The "Respond to Webhook" node is not supported in workflows initiated by the "n8n Form Trigger"` (aunque la documentación de `responseMode: responseNode` lo sugiera). > **Fix 2026-12-01:** quitar el nodo y usar `responseMode: onReceived` + `options.respondWithOptions.values.respondWith='text'` con `formSubmittedText` (mensaje personalizado renderizado en el HTML del formulario); ver sección "Encuesta CSAT con formulario n8n". |
| Webhook importado por CLI sin `webhookId` → 404 permanente | El nodo `webhook` creado por la UI lleva un `webhookId` (uuid) que `n8n import:workflow` **no** genera; sin él el endpoint da 404 `not registered` aunque el workflow esté `active` + publicado y se reinicie n8n. > **Fix 2026-12-02:** incluir `"webhookId": "<uuid>"` en el JSON del snapshot (ver `flows/zammad/Zammad CSAT token issuer.json`); verificar con `POST /webhook/<path>` → 200 tras `docker compose restart n8n`. |
| Selectores de ticket: `is set` / `not set` inexistente | `Selector::Sql` lanza `RuntimeError: Invalid operator 'is set'` para `ticket.<custom>` (los operadores existen en el listado pero no tienen rama SQL para tickets). > **Fix 2026-12-02:** usar `operator: is, value: ''` (evalúa `IN ('') OR IS NULL` = "vacío o NULL") e `is not` con `''` (evalúa `IS NOT NULL AND NOT IN ('')` = "tiene valor"); verificado con `Ticket.selectors` y con los triggers 14/15/11. |
| Import por CLI con `id` en el JSON | `n8n import:workflow` con campo `id` **sobrescribe el workflow en sitio** (no duplica); sin `id` crea uno nuevo. Útil para actualizar snapshots, pero peligroso si el id no existe (crea fila con ese id). > **Nota 2026-12-02:** tras import+`update:workflow --active`+`publish:workflow` hace falta reiniciar n8n para registrar webhooks; `n8n execute --id` no sirve para probar (choca con el task broker en el puerto 5679 del servidor en marcha) — probar vía webhook publicado. |
| Re-submit mostraba "¡Gracias!" sin registrar nada | `responseMode: onReceived` + `formSubmittedText` incrusta el mensaje **estático en el HTML al abrir el formulario** y lo muestra al enviar, antes de que el workflow valide — un re-submit (o token inválido/expirado) veía "¡Gracias! Su valoración fue registrada." falsamente. > **Fix 2026-12-03:** flujo a 9 nodos con nodo **Form Ending** (`operation: completion`, `typeVersion` 2.5) cuyo `completionTitle`/`completionMessage` son expresiones del outcome de `Validate and prepare`; el Form Trigger queda con Form conectado → el POST responde `formWaitingUrl` y el mensaje se renderiza **después** del workflow. `responseMode: lastNode` no sirve (solo retrasa, el texto sigue estático) y `Respond to Webhook` sigue prohibido. Certificado con 6 escenarios (spec §CSAT). |
| Correo de encuesta duplicado por carrera con el flujo enrich | Si el flujo `Zammad enrich ticket assets` hace su `PUT` (nota interna + campos) **después** de que el ticket se cierre pero antes de valorar, el trigger 11 vuelve a casar (`state_id is 4`, sin tag `csat_respondido`) y sale un segundo correo con el mismo enlace. > **Nota 2026-12-03:** preexistente (no lo introduce el token expirable ni el Form Ending); observado en ticket 41 (correo 15:46:31 + enrich 15:46:33 + correo 15:46:33). El segundo enlace es el mismo token determinista, así que no rompe nada; mitigación futura: condición `ticket.state_id has changed` en el trigger 11 o excluir artículos internos. |
