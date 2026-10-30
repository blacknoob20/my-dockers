#!/usr/bin/env bash
# =============================================================================
# analyze-image.sh - Diagnostica qué ocupa cada capa de una imagen Docker
# =============================================================================
# Uso:
#   ./analyze-image.sh wildfly42-alpine:latest
#
# Requisitos: docker y, opcionalmente, `dive` (https://github.com/wagoodman/dive)
# para un análisis más detallado capa por capa.
# =============================================================================
set -euo pipefail

IMAGE="${1:?Uso: $0 <imagen>}"

echo "=========================================================="
echo " Imagen: $IMAGE"
echo "=========================================================="
echo

# --- 1. Tamaños totales ------------------------------------------------------
echo "[1] Tamaños totales (docker images)"
echo "----------------------------------------------------------"
docker images --format \
  'table {{.Repository}}\t{{.Tag}}\t{{.Size}}' \
  | head -1
docker images --format \
  'table {{.Repository}}\t{{.Tag}}\t{{.Size}}' \
  "$IMAGE"
echo

# --- 2. Historial de capas (de más nueva a más vieja) -----------------------
echo "[2] Historial de capas y tamaño que aporta cada una"
echo "----------------------------------------------------------"
docker history --no-trunc --format \
  'table {{.CreatedBy}}\t{{.Size}}' \
  "$IMAGE" \
  | awk 'NR==1 {print; next} {gsub(/^[ \t]+/,"",$0); print}' \
  | cut -c1-160
echo

# --- 3. Tamaño del contenido dentro del contenedor --------------------------
echo "[3] Top 15 directorios más pesados DENTRO del contenedor"
echo "----------------------------------------------------------"
docker run --rm --entrypoint sh "$IMAGE" -c '
  du -sb /opt/jre-slim /opt/wildfly 2>/dev/null | sort -rn
  echo "---- desglose de /opt/wildfly ----"
  du -sb /opt/wildfly/* 2>/dev/null | sort -rn | head -10
  echo "---- desglose de /opt/wildfly/modules ----"
  du -sb /opt/wildfly/modules/system/layers/base/* 2>/dev/null \
    | sort -rn | head -15
' 2>/dev/null || echo "  (no se pudo ejecutar du dentro del contenedor)"
echo

# --- 4. Si `dive` está instalado, lanzarlo ---------------------------------
if command -v dive >/dev/null 2>&1; then
  echo "[4] Lanzando dive para análisis interactivo (Ctrl+C para salir)..."
  echo "----------------------------------------------------------"
  dive "$IMAGE"
else
  echo "[4] Tip: instala 'dive' para explorar capa por capa qué ficheros"
  echo "    añade/elimina cada paso del Dockerfile:"
  echo "    https://github.com/wagoodman/dive#installation"
fi
