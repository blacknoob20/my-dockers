# =============================================================================
# WildFly 42.0.0.Final sobre Alpine Linux + Eclipse Temurin JDK 21
# =============================================================================
# Imagen base: Alpine con OpenJDK 21 (Eclipse Temurin).
# Tamaño aproximado final: ~ 450 MB (frente a ~ 700+ MB de la imagen UBI).
# =============================================================================

# ---------- Etapa 1: construcción / descarga de WildFly -----------------------
FROM eclipse-temurin:21-jdk-alpine AS builder

ARG WILDFLY_VERSION=42.0.0.Final
ARG WILDFLY_SHA256= # opcional: pega aquí el SHA256 del tarball para verificarlo
ARG WILDFLY_URL=https://github.com/wildfly/wildfly/releases/download/${WILDFLY_VERSION}/wildfly-${WILDFLY_VERSION}.tar.gz

# Herramientas mínimas necesarias para descargar y descomprimir
RUN apk add --no-cache curl tar

WORKDIR /tmp

# Descarga del tarball de WildFly
RUN curl -fsSL --retry 3 ${WILDFLY_URL} -o wildfly.tar.gz \
  && if [ -n "${WILDFLY_SHA256}" ]; then \
  echo "${WILDFLY_SHA256}  wildfly.tar.gz" | sha256sum -c -; \
  fi \
  && mkdir -p /opt/wildfly \
  && tar -xzf wildfly.tar.gz -C /opt/wildfly --strip-components=1 \
  && rm -f wildfly.tar.gz

# ---------- Etapa 2: imagen final de runtime ---------------------------------
FROM eclipse-temurin:21-jdk-alpine

LABEL org.opencontainers.image.title="wildfly-alpine" \
  org.opencontainers.image.description="WildFly 42.0.0.Final on Alpine + Temurin JDK 21" \
  org.opencontainers.image.source="https://github.com/wildfly/wildfly" \
  org.opencontainers.image.licenses="Apache-2.0"

# Variables de entorno
ENV JBOSS_HOME=/opt/wildfly \
  WILDFLY_USER=wildfly \
  JAVA_OPTS="-Xms64m -Xmx512m -XX:MaxMetaspaceSize=256m" \
  LANG=C.UTF-8

# Paquetes necesarios: bash (WildFly usa scripts bash) y tzdata para hora local
RUN apk add --no-cache bash tzdata \
  && addgroup -S ${WILDFLY_USER} \
  && adduser -S -G ${WILDFLY_USER} -h ${JBOSS_HOME} -s /bin/bash ${WILDFLY_USER}

# Copiar WildFly ya descomprimido desde la etapa builder
COPY --from=builder /opt/wildfly ${JBOSS_HOME}

# Ajustar permisos y crear directorios de datos
RUN mkdir -p ${JBOSS_HOME}/standalone/data \
  && mkdir -p ${JBOSS_HOME}/standalone/log \
  && mkdir -p ${JBOSS_HOME}/standalone/deployments \
  && chown -R ${WILDFLY_USER}:${WILDFLY_USER} ${JBOSS_HOME}

USER ${WILDFLY_USER}

# Puertos expuestos:
#   8080 -> HTTP (aplicaciones)
#   8443 -> HTTPS (si se habilita TLS)
#   9990 -> Consola de administración (HTTP)
#   9993 -> Consola de administración (HTTPS)
EXPOSE 8080 8443 9990 9993

# Comando por defecto: arranque standalone escuchando en todas las interfaces
CMD ["sh", "-c", "${JBOSS_HOME}/bin/standalone.sh -b 0.0.0.0 -bmanagement 0.0.0.0"]
