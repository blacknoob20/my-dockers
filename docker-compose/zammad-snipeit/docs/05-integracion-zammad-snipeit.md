# 5. Integración Zammad ↔ Snipe-IT (enriquecimiento bajo demanda)

Spec canónico: `.ai/specs/zammad-tickets.md`. Este documento es la guía
operativa paso a paso. Complementa `04-workflows-sincronizacion.md`
(Tryton → Snipe-IT) y `manual-implementacion.md` §2.3/§8.

**Principio:** no hay sync Snipe-IT → Zammad. Al crear un ticket, Zammad avisa
por webhook, n8n consulta el estado **actual** en Snipe-IT y escribe el
resultado en el ticket. Ver tabla de responsabilidades en el spec.

---

## 5.1 Prerrequisitos

- Stack levantado (`docker compose up -d`) con Zammad (`http://localhost:8000`),
  Snipe-IT (`http://localhost:8080`) y n8n (`http://localhost:5678`).
- Flujo Tryton → Snipe-IT corriendo (los activos y titulares ya existen en Snipe-IT).
- `jq` instalado (los scripts lo exigen con mensaje claro si falta).

## 5.2 Primera vez en Zammad (wizard)

1. En **Notificación por correo electrónico** pulsar **Saltar** (el flujo no usa
   email; se configura después en Admin → Sistema → Correo si hace falta).
2. **Sistema**: nombre visible (p. ej. `Soporte EGOB`) y nombre corto.
3. **Diseño**: opcional, se puede saltar.
4. **Cuenta de administrador**: crearla (email + contraseña). Es el login para
   todo lo que sigue.

## 5.3 Usuarios de servicio y tokens

Crear dos usuarios (Admin → Usuarios → Nuevo). Campos opcionales
(web, teléfono, organización, dirección, VIP, nota) se dejan vacíos.

| # | Nombre / Apellido | Email | Contraseña | Roles |
|---|-------------------|-------|------------|-------|
| 1 | `svc` / `n8n` | `svc-n8n@guayas.gob.ec` | fuerte (anotarla) | ☑ **Agente** (RW en los grupos de tickets) |
| 2 | `svc` / `zammad-prov` | `svc-zammad-prov@guayas.gob.ec` | fuerte (anotarla) | ☑ **Administrar** |

Tokens (con cada usuario logueado: avatar abajo-izquierda → **Token Access** →
New Token; el valor **solo se muestra una vez**):

| Token | Usuario | Nivel | Variable | Uso |
|-------|---------|-------|----------|-----|
| `n8n-enrich` | `svc-n8n` | **Agent** | `ZAMMAD_TOKEN` | Runtime del webhook (`PUT /tickets/{id}` + nota) |
| `n8n-prov` | `svc-zammad-prov` | **Admin** | `ZAMMAD_TOKEN_PROV` | Solo el script de objetos, una vez |

Verificación:

```bash
curl -H "Authorization: Token token=<ZAMMAD_TOKEN>" \
  http://localhost:8000/api/v1/users?limit=1
# → 200 con JSON
```

> Sin rol **Agente** en el grupo del ticket, el `PUT` falla con 403/422 y el
> flujo lo registra en `Log Error`.

## 5.4 Variables de entorno (n8n)

En `envs/n8n.env` local (ignorado por git; plantilla en `envs/n8n.env.example`):

```bash
ZAMMAD_HOST=http://zammad-nginx:8080   # host INTERNO Docker, no localhost:8000
ZAMMAD_TOKEN=<token Agent de svc-n8n>
ZAMMAD_TOKEN_PROV=<token Admin de svc-zammad-prov>
```

Tras editarlas, **recrear n8n** (`env_file` solo se lee al crear el contenedor):

```bash
docker compose up -d --force-recreate n8n
```

## 5.5 Campos custom del ticket (una vez por instancia)

Opción recomendada — script idempotente (requiere `ZAMMAD_TOKEN_PROV`):

```bash
./scripts/zammad-ticket-objects.sh          # crea + migra
./scripts/zammad-ticket-objects.sh --check  # verifica presencia
docker compose restart zammad-railsserver zammad-scheduler zammad-websocket
```

Crea `snipe_asset_count` (integer), `snipe_asset_tags` y `snipe_asset_summary`
(textarea), visibles para el agente en vista/edición y ocultos en la creación.

Opción manual — Admin → Objetos → Ticket → 3 atributos con los mismos nombres
internos → *Update Database* → mismo reinicio.

### 5.5b Maestros de Mesa de Servicios (2026-11-27)

El script anterior **solo** crea los 3 campos `snipe_asset_*`. Los maestros
siguientes se sincronizaron desde la BD Zammad de desarrollo `dbzammad`
(`10.100.2.230:9440`, credenciales `TRYTON_DB_*` en `envs/zammad-db.env`):

| Objeto | Estado en local |
|--------|-----------------|
| Prioridades | `P4 - Baja` (id 1), `P3 - Media` (id 2, default), `P2 - Alta` (id 3), `P1 - Crítica` (id 4) |
| SLAs | P1 15 min/2 h · P2 30 min/4 h · P3 60 min/8 h · P4 120 min/24 h, calendario id 1 `Horario DTICS - Prefectura del Guayas` (11 feriados) |
| Campos Ticket | `servicio_catalogo` (15 servicios P1-P4), `area_departamento`, `activo_afectado`, `csat` |

Aplicado con `rails runner` en `zammad-railsserver` (el `ZAMMAD_TOKEN_PROV` de
`envs/n8n.env` pertenece a otra instancia), `ObjectManager::Attribute.add` +
`migration_execute` y reinicio de railsserver/scheduler/websocket. Los IDs de
prioridad se preservaron para no alterar tickets existentes ni las condiciones
`ticket.priority_id` de los SLAs. Fuera de alcance: grupos y derivación
automática servicio → área/prioridad. Detalle canónico en
`.ai/specs/zammad-tickets.md`, sección "Maestros de Mesa de Servicios".

### 5.5c Operación de Mesa de Servicios en local (2026-11-27)

Además de los maestros (§5.5b), se sincronizaron los objetos operativos de
`dbzammad`:

| Objeto | Estado en local |
|--------|-----------------|
| Grupos | `Soporte Técnico` (2), `Infraestructura` (3), `N3 (retirado)` (4, inactivo), `Proyectos (Desarrollo)` (5), `Telecomunicaciones` (6) |
| Usuarios | 7 responsables de escalamiento con los emails de dev (ids locales 16-22); 18 membrésias; `svc.n8n@…` → `svc-n8n@…` |
| Triggers | Acuse de recibo, auto-prioridad P1-P4 por catálogo, CSAT al cierre, derivación a Infraestructura/Telecomunicaciones |
| Módulos de texto | 8 respuestas predefinidas |
| Jobs | 32 reglas de escalamiento 50 %/75 %, activas, con nota interna + tag `escalado_50`/`escalado_75` + correo |
| Correo | `notificaciones@zammad.local` (canal de prueba), `notification_sender` de prueba, `fqdn=localhost:8000`, `http_type=http` |

Comprobado con tickets de prueba: `inc_infra_critica` → P1 + Infraestructura,
`inc_seguridad` → P1 + Telecomunicaciones, `falla_equipo` → P2,
`consulta_tecnica` → P4 (los tickets se borraron después).

> **Fix 2026-11-27 (grupo 2):** aplicado `customer_ticket_create_group_ids =
> ['2']` en `settings.id=115`. El selector de grupo del formulario de cliente
> queda restringido a Soporte Técnico (`Group.customer_create_groups_with_parent_ids
> = [2]`); `form_ticket_create_group_id = 2` (cambio deliberado en local; en dev
> era `1`/Users) para que el formulario cree directamente en Soporte Técnico.
> Verificado: ticket con `falla_equipo` → P2 + Soporte Técnico;
> `inc_infra_critica` → P1 + Infraestructura.
>
> **Correos de prueba y CSAT (Fix 2026-11-30):** 12 usuarios comparten
> `blacknoob20@gmail.com`; el usuario sistema id 1 está en `-`. Los 32 jobs usan
> `userid_16…22`. El emisor del trigger es `blacknoob20+notificaciones@gmail.com`
> (alias `+`, misma bandeja) enlazado al canal SMTP `smtp.gmail.com:587` con
> STARTTLS; los 6 grupos tienen `email_address_id=1` y `notification_sender`
> apunta al alias (se ajustó por Rails runner: `frontend=false`, no editable en
> UI). El alias es obligatorio porque Zammad omite la notificación si el
> destinatario también es dirección del sistema. Certificado con ticket 72028:
> artículo de encuesta generado y `Send email to: 'blacknoob20@gmail.com'` en el
> log del scheduler, sin `failed_emails`.

### 5.5d Encuesta CSAT con formulario n8n (2026-11-30; token expirable 2026-12-02)

El correo de la encuesta incluye un enlace a `http://localhost:5678/form/csat?ticket_id=<id>&token=<sha256>`. El token **no es estático**: es `sha256("<ticket_id>.<created_at>.<CSAT_SECRET>")`, emitido al crear el ticket por el flujo **`Zammad CSAT token issuer`** (webhook `POST /webhook/csat-token-issuer` llamado por los triggers `Emitir token CSAT` y `Reparar token CSAT`) y guardado en el campo custom `csat_token` (oculto en UI). **Expira 7 días después del cierre** del ticket.

El flujo **`Zammad CSAT survey`** (`wu8Kxou0m3t08yOd`, snapshot `flows/zammad/Zammad CSAT survey.json`) hace:

1. Form Trigger con radio de 5 estrellas (simulado con radio buttons, n8n no tiene widget nativo) y campos ocultos `ticket_id`/`token`.
2. Code `Check form input`: valida formatos (`ticket_id` numérico, `csat` 1-5, `token` `^[0-9a-f]{64}$`) y devuelve un **outcome** `{ok, caso, titulo, mensaje}` (nunca lanza).
3. HTTP GET `/api/v1/tickets/{id}` con la credencial `httpHeaderAuth` (`Zammad Header Auth`) para leer el estado real del ticket (`onError: continue` — si la API falla no mata el workflow).
4. Code `Validate and prepare`: 5 checks con su mensaje — token emitido, token == `csat_token` almacenado (comparación XOR), `csat` aún vacío, `state_id==4`, `now < close_at + 7d`.
5. IF `¿Valoración válida?` (`$json.ok`): `true` → guardar; `false` → directo a la pantalla final.
6. `PUT /api/v1/tickets/{id}` con `{"state_id":2,"csat":"5"}` (Zammad no permite PUT sobre ticket cerrado).
7. `POST /api/v1/tags/add` con `item: csat_respondido`.
8. `PUT /api/v1/tickets/{id}` con `{"state_id":4}`. El trigger CSAT excluye el tag, así que **no se reenvía** la encuesta.
9. **Form Ending** (nodo `Form`, operación `completion`): pantalla final con título/mensaje **dinámicos** según el outcome (`completionTitle`/`completionMessage` con expresiones sobre `Validate and prepare`), con el mismo estilo DTICS.

El mensaje final depende del caso: *"¡Gracias! Su valoración fue registrada."* (ok), *"Este ticket ya fue evaluado — calificación X (fecha)"*, *"El enlace no es válido"*, *"El enlace expiró"*, *"Todavía no se puede valorar"* o *"No se pudo verificar el ticket"*.

El trigger de correo (id 11) exige además `ticket.csat_token is not ''`: si el issuer estaba caído al crear el ticket, **no se envía un enlace inválido** — el trigger `Reparar token CSAT` emite el token en la próxima actualización (idempotente).

> **Nota (Form Ending 2026-12-03):** antes el mensaje "¡Gracias!" estaba incrustado estático en el HTML (`responseMode: onReceived` + `formSubmittedText`) y se mostraba **antes** de validar — un re-submit veía "¡Gracias!" sin registrar nada. Con el Form Ending la respuesta se renderiza después del workflow. El nodo *Respond to Webhook* sigue **no** soportado con este trigger (devuelve 500) y `responseMode: lastNode` solo retrasa el texto estático.

Variables en `envs/n8n.env` (ignorado): `CSAT_SECRET` (derivación del token, solo la usa el issuer) y `N8N_BLOCK_ENV_ACCESS_IN_NODE=false` (obligatorio para `$env`). El token Zammad ya **no** es variable de entorno (desde 2026-12-04): vive como credencial n8n `httpHeaderAuth` (`Zammad Header Auth`) y los 5 nodos HTTP la usan con `authentication: genericCredentialType`. El token se crea con `preferences: {permission: ['ticket.agent']}` para `svc-n8n` (miembro de todos los grupos); con preferencias vacías Zammad responde 422. Tras importar/publicar el flujo por CLI hay que `docker compose restart n8n` para registrar el webhook (y el snapshot del webhook debe incluir `webhookId`; ver spec §Errores conocidos).

Certificado local 2026-12-03: 6 escenarios con el Form Ending — re-submit → *"Este ticket ya fue evaluado (calificación 5 …)"*, token alterado → *"Enlace no válido"*, `close_at` −8 días → *"El enlace expiró"*, ticket abierto → *"Todavía no se puede valorar"*, formato inválido → *"Enlace no válido"*, valoración nueva → *"¡Gracias!"* con `csat=5` y re-cerrado (ticket 41). Certificado previo: ticket 39 (token expirable, 2026-12-02) y ticket 72029 → `csat=5`, estado `closed`, sin artículo de encuesta nuevo.

## 5.6 Importar y activar el workflow en n8n

1. En cada n8n (casa/trabajo): Credentials → **Header Auth** nueva, nombre
   `Header Auth zammad` (o el que prefieras; la clave del mapa es
   `zammad_header`), Name `Authorization`, Value `Token token=<ZAMMAD_TOKEN>`
   escrito a mano (sin `\r`/espacios finales).
2. Anotar su ID en los mapas locales (ignorados por git):
   `envs/n8n-creds.{casa,trabajo}.json` → clave `zammad_header`.
   Igual con el workflow ya creado: `envs/n8n-workflows.{casa,trabajo}.json` →
   clave `zammad` (plantilla en los `.example.json`).
3. Remapear el snapshot (sabor casa, con sentinela
   `ZAMMAD_HEADER_PENDIENTE` hasta el paso 1):
   `./scripts/n8n-remap.sh --to trabajo "flows/zammad/Zammad enrich ticket assets.json"`
   e importar el resultado en la UI (o `push` cuando el vivo ya exista,
   verificado en trabajo: `push --to trabajo --restart`).
4. **Activar** el workflow en n8n (el snapshot viaja inactivo). Sin activar, el
   webhook responde 404 y Zammad agota sus 4 reintentos.
5. Copiar la **Production URL** del nodo `Zammad ticket created`
   (`http://<host>:5678/webhook/zammad-ticket-created`).

## 5.7 Webhook + Trigger en Zammad

**Webhook** (Admin → Gestionar → Webhooks → Nuevo):

| Campo | Valor |
|-------|-------|
| Nombre | `n8n enrich ticket` |
| Endpoint | `http://n8n:5678/webhook/zammad-ticket-created` (servicio Docker en red `net`) |
| Método | `POST` |
| Autenticación | ninguna (red interna; MVP sin HMAC) |
| Custom payload | activado: |

```json
{
  "ticket_id": "#{ticket.id}",
  "ticket_number": "#{ticket.number}",
  "customer_email": "#{ticket.customer.email}"
}
```

**Trigger principal** (Admin → Gestionar → Triggers → Nuevo): ticket nuevo

| Campo | Valor |
|-------|-------|
| Nombre | `Enriquecer ticket con Snipe-IT` |
| Activated by | `Action` |
| Action execution | `Selective` |
| Condición | `Ticket → Action → is → created` |
| Acción | `Notification → Webhook → n8n enrich ticket` |

> Solo `created`: las actualizaciones del propio flujo (`PUT`) no re-disparan.

**Macro + Trigger de reintento** (para técnicos, mismo webhook)

Macro `Reintentar activos Snipe-IT` (Admin → Macros → Nuevo):

| Paso | Acción | Valor |
|------|--------|-------|
| 1 | Ticket → Tags | `add` `snipe_enrichment_retry` |
| 2 | Artículo | `type: note`, `internal: true`, `subject: Activos Snipe-IT solicitado`, `body: Reintento de activos Snipe-IT solicitado` |

> El tag lo agrega la Macro con un clic del técnico; la nota interna es necesaria
> porque `ticket.tags` solo no dispara `Action is updated` (limitación documentada).
> `tag_remove` en n8n elimina solo ese tag después (no-op si no existe).

Trigger `Reintentar activos Snipe-IT` (Admin → Triggers → Nuevo):

| Campo | Valor |
|-------|-------|
| Nombre | `Reintentar activos Snipe-IT` |
| Activated by | `Action` |
| Action execution | `Selective` |
| Condiciones | `Ticket → Action → is → updated` **AND** `Ticket → Tags → contains one → snipe_enrichment_retry` |
| Acción | `Notification → Webhook → n8n enrich ticket` |

Alternativa por consola (mismo resultado, verificado 2026-09-10):

```bash
docker exec zammad-snipeit-zammad-railsserver-1 /opt/zammad/bin/rails runner \
  "Trigger.create!(name: 'Enriquecer ticket con Snipe-IT', \
  condition: {'ticket.action' => {'operator' => 'is', 'value' => 'create'}}, \
  perform: {'notification.webhook' => {'webhook_id' => '1'}}, \
  activator: 'action', execution_condition_mode: 'selective', \
  active: true, created_by_id: 1, updated_by_id: 1)"

Trigger retry (mismo webhook):

docker exec zammad-snipeit-zammad-railsserver-1 /opt/zammad/bin/rails runner \
  "Trigger.create!(name: 'Reintentar activos Snipe-IT', \
  condition: {'ticket.action' => {'operator' => 'is', 'value' => 'update'}, 'ticket.tags' => {'operator' => 'contains one', 'value' => 'snipe_enrichment_retry'}}, \
  perform: {'notification.webhook' => {'webhook_id' => '1'}}, \
  activator: 'action', execution_condition_mode: 'selective', \
  active: true, created_by_id: 1, updated_by_id: 1)"
```

> El `value` almacenado es `create` (la UI lo muestra como `created`) y el
> perform referencia `webhook_id` (ver `TriggerWebhookJob#webhook_id`).

## 5.8 Pruebas

1. Cliente con 2–4 activos asignados en Snipe-IT → crear ticket → customs con
   `N`/tags/`snipe_asset_summary` bloque **4 líneas sin cabecera** `NN categoría (modelo)`/`   tag`/`   estado`/`   S/N serial` (categoría=`r.category.name`, modelo=`r.model.name`, `S/N` vacío si `s/n`, blank line entre bloques, datos reales Snipe-IT) + nota interna tabla ASCII `ACTIVOS SNIPE-IT (N)` + `+---+`/`| # | MODELO | CATEGORIA | TAG | ESTADO | S/N |`/`+---+` (anchos `max(header, celdas)` +2, `padEnd`, sanitizada, alineación perfecta).
2. Cambiar un activo en Snipe-IT → nuevo ticket → refleja el cambio.
3. Cliente inexistente en Snipe-IT → `0`/vacíos + nota explicativa.
4. Cliente sin activos → `0`/vacíos + nota.
5. Email con mayúsculas/espacios → match igual (normalización LOWER+trim).
6. Auditoría: `SELECT * FROM integration_sync_log WHERE entity='ticket' ORDER BY id DESC LIMIT 5;`
7. Confirmar que el `PUT` no genera una segunda ejecución del webhook.
8. Reintento técnico (mismo ticket): aplicar Macro `Reintentar activos Snipe-IT` → Trigger `update`+tag dispara mismo webhook → n8n elimina tag antes del `PUT` y actualiza ticket con tabla ASCII (una sola ejecución, sin loop, tag desaparece).
9. Reintento fallido: provocar `PUT` 422 (p. ej. `article` sin body) → verificar nota interna `Activos Snipe-IT (error)` + tag `snipe_enrichment_retry` re-agregado y visible en Overview `Reintentos activos pendientes`.

> **Formato UX vigente 2026-10-05 (4 líneas `snipe_asset_summary`, sin cabecera) + 2026-09-15 (tabla ASCII `note_body`):** `snipe_asset_summary` usa N×(`NN categoría (modelo)`/`   tag`/`   estado`/`   S/N serial`) separados por blank line, orden por `asset_tag` (categoría=`r.category.name`, `S/N` vacío si `serial='s/n'`, valores reales sin `OK`/`MAL`, **sin** cabecera `ACTIVOS SNIPE-IT (N)`); `note_body` cuando `N>0` es tabla ASCII `ACTIVOS SNIPE-IT (N)` + `+---+`/`| # | MODELO | CATEGORIA | TAG | ESTADO | S/N |`/`+---+` + filas `| 01 | … |` (anchos `max(header, celdas)` +2, celdas sanitizadas `\r/\n/\t/|→/`, `padEnd`, alineación perfecta). Ejemplo en spec `.ai/specs/zammad-tickets.md` (bloque 4 líneas y tabla 2 activos).
> **Fix 2026-10-05 (sync formato):** el summary vivo venía en 4 líneas sin cabecera desde el
> 2026-09-16 (edición en UI de n8n sin exportar) mientras docs/spec decían 5 líneas con cabecera;
> decisión: se mantiene el formato 4 líneas y se sincronizan docs/spec/checklist (ver Fix 2026-10-05
> en el spec). Re-verificado end-to-end el 2026-10-05: ticket `72019` (77 activos) + negativos.
> **Datos de prueba:** el caso positivo exige un email que exista en Zammad
> (customer del ticket) **y** en Snipe-IT (usuario con activos). En el lab no
> había solape: se creó el customer `adriana.leon@guayas.gob.ec` (1 activo,
> tag `1410107-000650`, categoría `EQUIPO DE PROYECCION`) y el ticket descartable id 3 / `72003` (verificado 2026-09-14 con formato 5 líneas: `01 POWERLITE118`/`   EQUIPO DE PROYECCION`/`   1410107-000650`/`   good: Bueno`/`   S/N s/n`). Checklist
> interactivo: `docs/checklist-zammad-enrich-ticket-assets.html`.

## 5.9 Problemas frecuentes

| Síntoma | Causa probable |
|---------|----------------|
| Webhook 404 | Workflow inactivo en n8n, o path distinto a `zammad-ticket-created` |
| `Log Error` con 401 | `Header Auth zammad` con token viejo / usuario sin rol Agente en el grupo |
| `Log Error` con 422 | Falta un campo custom (§5.5) o el grupo no admite al usuario de integración |
| `ECONNREFUSED` a Zammad/Snipe | Host `localhost` en vez de `zammad-nginx:8080` / `snipe-it:80` |
| Campos vacíos en tickets viejos | Normal: los objetos nuevos no rellenan tickets existentes (solo los nuevos se enriquecen) |
| Sentinela sin remapear | Crear la credencial (§5.6.1), anotar IDs y re-ejecutar `n8n-remap.sh` (v1.3.0+) |
| 401 `Can't find User for Token` con token "correcto" | Si el `.env` tiene comentario inline (`TOKEN=abc # nota`), los lectores `cut -d= -f2-` lo pegan al valor. Los scripts ya recortan con `cut -d' ' -f1`; preferir comentarios en línea propia |
| 401 `Can't find User for Token` con `ZAMMAD_TOKEN_PROV` en **local** | Token perteneciente a otra instancia (no es el caso del comentario inline). > **Fix 2026-11-27:** aprovisionar con `rails runner` en el contenedor; para verificar por API crear token admin temporal con `preferences: {permission: ['admin']}` y borrarlo al terminar (§5.5b). |
| Trigger de derivación falla con `Group can't be blank` | `ticket.group_id.value` debe ser escalar en el perform; convertirlo en array lo rompe. > **Fix 2026-11-27:** preservar el tipo original al re-mapear IDs (§5.5c). |
| Ticket P2/P4 queda en `Users` en vez de Soporte Técnico | El selector de grupo del cliente no estaba restringido. > **Fix 2026-11-27:** `customer_ticket_create_group_ids=['2']` aplicado; verificado P2 → Soporte Técnico (§5.5c). |
| `User.find_by(email:)` ambiguo con la casilla compartida | 12 usuarios comparten `blacknoob20@gmail.com`. > **Fix 2026-11-27:** decisión de laboratorio; usuario sistema id 1 restaurado a `-`, resolución verificada en id 16; los jobs van por `userid_`, no por email. |
| 422 `Cannot follow-up on a closed ticket` desde el formulario CSAT | Zammad no permite PUT sobre ticket cerrado. > **Fix 2026-11-30:** reabrir, guardar `csat`, agregar tag `csat_respondido` y cerrar (§5.5d). |
| 422 con el token Zammad de preferencias vacías | El token necesita permiso explícito. > **Fix 2026-11-30:** crear con `permission: ['ticket.agent']` para `svc-n8n`. > **Fix 2026-12-04:** el token vive en la credencial `httpHeaderAuth` (`Zammad Header Auth`), no en `envs/n8n.env`. |
| `/form/csat` da 404 tras importar el flujo | Webhook no registrado. > **Fix 2026-11-30:** reiniciar n8n tras importar/publicar. |
| 500 `The "Respond to Webhook" node is not supported in workflows initiated by the "n8n Form Trigger"` | No se puede usar `responseMode: responseNode` con Form Trigger. > **Fix 2026-12-01:** `responseMode: onReceived` + `respondWithOptions.formSubmittedText` para el mensaje de confirmación (§5.5d). |
| Webhook del issuer 404 tras import por CLI | `n8n import:workflow` no genera el `webhookId` del nodo webhook; sin él el endpoint queda 404 para siempre. > **Fix 2026-12-02:** snapshot con `"webhookId"` incluido + `docker compose restart n8n` tras import/publicar (§5.5d). |
| Re-submit mostraba "¡Gracias!" sin registrar nada | `formSubmittedText` se incrusta estático al abrir el formulario y se muestra antes de validar. > **Fix 2026-12-03:** nodo **Form Ending** con mensajes dinámicos según el outcome (§5.5d); el nodo *Respond to Webhook* sigue prohibido con Form Trigger y `responseMode: lastNode` solo retrasa el texto estático. |
| `Invalid operator 'is set'` al crear triggers CSAT | Zammad no soporta `is set`/`not set` en selectores de ticket. > **Fix 2026-12-02:** `is ''` (vacío o NULL) / `is not ''` (tiene valor) en los triggers `Emitir token CSAT`, `Reparar token CSAT` y el de correo (§5.5d). |
| `ok:false` con `ticket_id: 0` y `customer_email: ""` | `Extract Ticket` leyó fuera de `$json.body` (n8n envuelve el payload del webhook). > **Fix 2026-09-10:** leer `$json.body?.ticket_id` con fallback plano; verificado en exec 1833 (`integration_sync_log` ids 15-16). |
| Reintento técnico no dispara | La Macro solo agrega `snipe_enrichment_retry`; `ticket.tags` no dispara `Action is updated`. > **Fix 2026-09-16:** Macro con 2 acciones: `Tags add` + nota interna `Reintento de activos Snipe-IT solicitado`. El flujo elimina solo ese tag antes del `PUT` (`DELETE /api/v1/tags/remove`, no-op si no existe), evitando loop; si el `PUT` falla, la macro se vuelve a pulsar. |
| Reintento fallido sin feedback | `PUT` fallido dejaba solo `Log Error` en Postgres sin señal en Zammad. > **Fix 2026-09-17:** rama `Ticket Updated?` false añade `Add Error Note` (`PUT` nota `Activos Snipe-IT (error)`) + `Add Retry Tag` (`POST /tags/add`); el técnico ve el error en el hilo y el tag en el Overview. |
| `Log Error` con `{"code":"ERR_INVALID_HTTP_TOKEN"}` | Credencial Header Auth mal formada. Caso real 2026-09-10: el campo **Name** decía `Zammad ticket auth` (espacios = header name inválido → Node rechaza antes de enviar) y el **Value** era `=<token>` (sin prefijo `Token token=`). > **Fix 2026-09-10:** Name `Authorization`, Value `Token token=<token>` escrito a mano; no es 401/403. |
| `ok:true` pero el ticket no cambia (PUT 200, Rails muestra solo `{"id" => "3"}`) | Al nodo HTTP le falta `"sendBody": true`: n8n ignora `jsonBody` y envía cuerpo vacío. > **Fix 2026-09-10:** añadir `"sendBody": true` en `Update Zammad Ticket` + push; verificado por barrido de todos los POST/PUT/PATCH de `flows/*/*.json` (era el único sin la llave). |
| Token visible en `integration_sync_log` | `Log Error` serializaba `$json.error` crudo, que incluye `options.headers.Authorization`. > **Fix 2026-09-10:** `Log Error` solo guarda `{message, code, status}`; fila afectada redactada por SQL. Nunca guardar el error crudo de un HTTP con auth. |
| 422 `No lookup value found for 'customer'` al crear ticket por API | El customer debe existir; en el flujo real siempre existe (crea el ticket) |
| `push --to casa` con `n8n-remap: no hay acceso a docker-postgres-1` en Mac lab | Script < v1.3.1 fijaba el contenedor Linux `docker-postgres-1`; en Mac lab el postgres de n8n es `dbs-postgres`. > **Fix 2026-09-15 (v1.3.1):** auto-detección del contenedor; el push del flujo a casa además requiere `zammad` en `envs/n8n-workflows.casa.json` y `zammad_header` en `envs/n8n-creds.casa.json` (sin la 2ª, el push deja el ID del snapshot y avisa). |
