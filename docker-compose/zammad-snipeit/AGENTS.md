# AGENTS.md — Stack `docker-compose/zammad-snipeit/`

Snipe-IT (`:8080`), Zammad (`:8000`) y n8n (`:5678`) en un compose; DBs en contenedores externos compartidos (`dbs-postgres`, `dbs-mariadb`, red `docker_net`). Arquitectura y setup en `docs/manual-implementacion.md` §4.

## Engram (memoria de sesiones)

Engram guarda contexto entre sesiones; el código vigente manda (ver regla global). Disparadores específicos de este stack:

- Antes de abrir `flows/*.json` (2000+ líneas), `sql/`, `docs/04*` o `execution_data`, hacer `mem_search` con 2-3 keywords (ej. `Users Ready timeout`, `Bulk Save DISTINCT ON`, `execution pruning`).
- Tras cada decisión/bugfix/descubrimiento/config: `mem_save` inmediato con formato **What / Why / Where / Learned**, `scope: project` y `topic_key` estable para upsert (no duplicar).
- Al cerrar o decir "listo": `mem_session_summary` obligatorio (Goal / Instructions / Discoveries / Accomplished / Next Steps / Relevant Files).
- No guardar runs exitosos sin aprendizaje ni dumps de `execution_data`.
- **Prohibición total de secretos:** nunca guardar valores de `TRYTON_PASS`, `SNIPEIT_TOKEN`, `MAIL_TOKEN`, `DB_*_PASSWORD`, llaves Passport ni emails de titulares; solo nombres (`envs/n8n.env`, `httpBearerAuth PipxV96bF9YxckC4`).

## Fuentes de verdad

| Tema | Dónde |
|------|-------|
| Sync Tryton → Snipe-IT (canónico) | `.ai/specs/tryton-activos.md`, espejo `docs/04-workflows-sincronizacion.md` |
| Enriquecimiento Zammad (canónico) | `.ai/specs/zammad-tickets.md`, espejo `docs/05-integracion-zammad-snipeit.md` |
| Índice de docs y orden de lectura | `docs/README.md` |
| Arquitectura, volúmenes, `.env`, producción | `docs/manual-implementacion.md` (§4, §8.3) |
| Setup desde cero por ambiente | `docs/00-instructivo-implementacion.txt` |
| DBs externas / volver a internas | `.ai/specs/external-databases.md` |

## Guardrails

- `scripts/reset-sync.sh` borra **TODOS** los assets en Snipe-IT (LAB ONLY): no ejecutar sin confirmación explícita.
- `scripts/n8n-remap.sh push` escribe directo en la DB del n8n vivo: siempre `--dry-run` primero.
- `envs/*.env` son locales e ignorados por git: no commitear, no imprimir valores (plantillas en `*.env.example`).
- Sin `snipe-data/snipeit/keys/` (llaves Passport) toda la API de Snipe-IT responde 500 `Invalid key supplied`.
- `./scripts/init-external-dbs.sh` una vez antes del primer `docker compose up` (crea DBs/roles externos).
- Cambios de comportamiento → actualizar spec + docs en el mismo changeset (ver `AGENTS.md` raíz).
