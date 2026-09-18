#!/usr/bin/env bash
# ============================================================================
# clickup_export_tasks.sh
# Descarga masiva de tareas de ClickUp a un solo archivo JSON.
#
# Modos:
#   --list <list_id>   Descarga tareas de una lista específica.
#   (sin --list)       Descarga tareas de todo el workspace.
#
# Uso:
#   export CLICKUP_TOKEN="pk_..."
#   bash clickup_export_tasks.sh                     # workspace completo
#   bash clickup_export_tasks.sh --list 901703156817  # lista específica
#
# Flags opcionales:
#   --token <valor>    Token de ClickUp (alternativa a la env var)
#   --team <id>        Workspace ID (default: 3121590)
#   --output <archivo> Nombre del archivo de salida
#   --delay <seg>      Segundos entre requests (default: 1.5)
#   --help             Muestra esta ayuda
# ============================================================================
set -euo pipefail

# ---------------------------------------------------------------------------
# Defaults
# ---------------------------------------------------------------------------
TOKEN="${CLICKUP_TOKEN:-}"
TEAM_ID="${CLICKUP_TEAM_ID:-3121590}"
LIST_ID=""
OUTPUT=""
DELAY=1.5
MAX_RETRIES=3
PAGE=0

# ---------------------------------------------------------------------------
# Parseo de argumentos
# ---------------------------------------------------------------------------
show_help() {
  sed -n '/^# Uso:/,/^# ====/{/^# ====/d;s/^# //;s/^#//;p}' "$0"
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --token)  TOKEN="$2"; shift 2 ;;
    --team)   TEAM_ID="$2"; shift 2 ;;
    --list)   LIST_ID="$2"; shift 2 ;;
    --output) OUTPUT="$2"; shift 2 ;;
    --delay)  DELAY="$2"; shift 2 ;;
    --help)   show_help ;;
    *)
      echo "Error: opción desconocida '$1'" >&2
      echo "Usa --help para ver las opciones." >&2
      exit 1
      ;;
  esac
done

# ---------------------------------------------------------------------------
# Validaciones
# ---------------------------------------------------------------------------
if [[ -z "$TOKEN" ]]; then
  echo "Error: define CLICKUP_TOKEN o pasa --token <valor>" >&2
  exit 1
fi

if [[ -n "$LIST_ID" ]]; then
  ENDPOINT="list/${LIST_ID}/task"
  SOURCE_TYPE="list"
  SOURCE_ID="$LIST_ID"
  [[ -z "$OUTPUT" ]] && OUTPUT="clickup_list_${LIST_ID}.json"
else
  ENDPOINT="team/${TEAM_ID}/task"
  SOURCE_TYPE="workspace"
  SOURCE_ID="$TEAM_ID"
  [[ -z "$OUTPUT" ]] && OUTPUT="clickup_tasks_${TEAM_ID}.json"
fi

# ---------------------------------------------------------------------------
# Setup temporal
# ---------------------------------------------------------------------------
TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

TOTAL_TASKS=0
PAGE_COUNT=0

echo "=== ClickUp Export ===" >&2
echo "Modo:   $SOURCE_TYPE ($SOURCE_ID)" >&2
echo "Salida: $OUTPUT" >&2
echo "Delay:  ${DELAY}s entre requests" >&2
echo "" >&2

# ---------------------------------------------------------------------------
# Bucle de paginación
# ---------------------------------------------------------------------------
while true; do
  # Delay entre requests (excepto la primera)
  if [[ $PAGE -gt 0 ]]; then
    sleep "$DELAY"
  fi

  URL="https://api.clickup.com/api/v2/${ENDPOINT}?include_closed=true&subtasks=true&include_timl=true&archived=false&page=${PAGE}"

  # Request con retry en 429/409
  ATTEMPT=0
  while true; do
    HTTP_CODE=$(curl -s -o "$TMPDIR/page_${PAGE}.json" -w "%{http_code}" \
      -H "Authorization: $TOKEN" \
      -H "Accept: application/json" \
      "$URL")

    if [[ "$HTTP_CODE" == "200" ]]; then
      # Verificar que la respuesta no sea un error de ClickUp disfrazado de 200
      if jq -e '.err' "$TMPDIR/page_${PAGE}.json" >/dev/null 2>&1; then
        ERR_MSG=$(jq -r '.err' "$TMPDIR/page_${PAGE}.json")
        ERR_CODE=$(jq -r '.ECODE // "N/A"' "$TMPDIR/page_${PAGE}.json")
        echo "Error de ClickUp: $ERR_MSG (ECODE: $ERR_CODE)" >&2
        echo "HTTP 200 pero la API retornó un error. ¿Token válido?" >&2
        exit 1
      fi
      break
    elif [[ "$HTTP_CODE" =~ ^(429|409)$ ]]; then
      ATTEMPT=$((ATTEMPT + 1))
      if [[ $ATTEMPT -ge $MAX_RETRIES ]]; then
        echo "Error: máximos reintentos para página $PAGE (HTTP $HTTP_CODE)" >&2
        exit 1
      fi
      RETRY_AFTER=$(jq -r '.retry_after // 5' "$TMPDIR/page_${PAGE}.json" 2>/dev/null || echo 5)
      echo "HTTP $HTTP_CODE — reintentando en ${RETRY_AFTER}s (intento $ATTEMPT/$MAX_RETRIES)..." >&2
      sleep "$RETRY_AFTER"
    else
      echo "Error: HTTP $HTTP_CODE en página $PAGE" >&2
      # Mostrar mensaje de error de la API si existe
      if [[ -s "$TMPDIR/page_${PAGE}.json" ]]; then
        ERR_MSG=$(jq -r '.err // empty' "$TMPDIR/page_${PAGE}.json" 2>/dev/null)
        ERR_CODE=$(jq -r '.ECODE // empty' "$TMPDIR/page_${PAGE}.json" 2>/dev/null)
        if [[ -n "$ERR_MSG" ]]; then
          echo "  ClickUp: $ERR_MSG (ECODE: $ERR_CODE)" >&2
        else
          cat "$TMPDIR/page_${PAGE}.json" >&2
        fi
      fi
      exit 1
    fi
  done

  # Verificar que la respuesta tenga el campo tasks
  if ! jq -e '.tasks' "$TMPDIR/page_${PAGE}.json" >/dev/null 2>&1; then
    echo "Error: la respuesta no contiene el campo 'tasks':" >&2
    jq '.' "$TMPDIR/page_${PAGE}.json" >&2
    exit 1
  fi

  # Extraer tareas de esta página
  TASK_COUNT=$(jq '.tasks | length' "$TMPDIR/page_${PAGE}.json")
  echo "Página $PAGE: $TASK_COUNT tareas" >&2

  # Condición de parada: sin tareas
  if [[ "$TASK_COUNT" -eq 0 ]]; then
    rm -f "$TMPDIR/page_${PAGE}.json"
    break
  fi

  # Guardar array de tareas de esta página
  jq '.tasks' "$TMPDIR/page_${PAGE}.json" > "$TMPDIR/tasks_${PAGE}.json"
  rm -f "$TMPDIR/page_${PAGE}.json"

  TOTAL_TASKS=$((TOTAL_TASKS + TASK_COUNT))
  PAGE_COUNT=$((PAGE_COUNT + 1))
  PAGE=$((PAGE + 1))
done

# ---------------------------------------------------------------------------
# Combinar todas las páginas en un solo JSON
# ---------------------------------------------------------------------------
echo "" >&2
echo "Combinando $PAGE_COUNT páginas ($TOTAL_TASKS tareas totales)..." >&2

if [[ $PAGE_COUNT -eq 0 ]]; then
  jq -n \
    --arg type "$SOURCE_TYPE" \
    --arg id "$SOURCE_ID" \
    '{ tasks: [], total_count: 0, pages_fetched: 0, source: { type: $type, id: $id } }' \
    > "$OUTPUT"
else
  # Unir todos los arrays de tareas (evitar arglist too long)
  find "$TMPDIR" -name 'tasks_*.json' -print0 | sort -z | xargs -0 jq -s 'add' > "$TMPDIR/all_tasks.json"

  # Envolver con metadata (usar slurpfile para evitar arglist too long)
  jq -n \
    --slurpfile tasks "$TMPDIR/all_tasks.json" \
    --argjson total "$TOTAL_TASKS" \
    --argjson pages "$PAGE_COUNT" \
    --arg type "$SOURCE_TYPE" \
    --arg id "$SOURCE_ID" \
    '{ tasks: $tasks[0], total_count: $total, pages_fetched: $pages, source: { type: $type, id: $id } }' \
    > "$OUTPUT"
fi

echo "" >&2
echo "✅ Listo: $OUTPUT ($TOTAL_TASKS tareas, $PAGE_COUNT páginas)" >&2
