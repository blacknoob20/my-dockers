# =============================================================================
# WildFly 42.0.0.Final sobre Alpine - versión OPTIMIZADA (~250-300 MB)
# =============================================================================
# Estrategia frente a la versión anterior (708 MB):
#   1. jlink -> genera un JRE a medida (~80-100 MB) en lugar del JDK completo
#      (~200 MB). Incluye jdk.compiler para que sigan compilándose JSPs en runtime.
#   2. Elimina de WildFly: docs/, appclient/, domain/, welcome-content/,
#      scripts Windows, historial XML, etc.
#   3. Capas RUN fusionadas y cache de apk limpio.
#   4. Imagen final sin herramientas de build (curl, tar, bash de builder).
#   5. COPY --chown para asignar propiedad en la copia (sin capa duplicada por chown).
# =============================================================================

# ---------- Etapa 1: descarga y limpieza de WildFly ---------------------------
FROM eclipse-temurin:21-jdk-alpine AS wildfly-builder

ARG WILDFLY_VERSION=42.0.0.Final
ARG WILDFLY_URL=https://github.com/wildfly/wildfly/releases/download/${WILDFLY_VERSION}/wildfly-${WILDFLY_VERSION}.tar.gz

RUN apk add --no-cache curl tar && \
  curl -fsSL ${WILDFLY_URL} -o /tmp/wildfly.tar.gz && \
  mkdir -p /opt/wildfly && \
  tar -xzf /tmp/wildfly.tar.gz -C /opt/wildfly --strip-components=1 && \
  rm -f /tmp/wildfly.tar.gz && \
  # --- Eliminar contenido prescindible de WildFly -------------------------
  rm -rf /opt/wildfly/docs \
  /opt/wildfly/appclient \
  /opt/wildfly/domain \
  /opt/wildfly/standalone/configuration/standalone_xml_history \
  /opt/wildfly/standalone/tmp \
  /opt/wildfly/standalone/data \
  /opt/wildfly/standalone/log \
  /opt/wildfly/bin/*.bat \
  /opt/wildfly/bin/*.ps1 \
  /opt/wildfly/bin/*.cmd \
  /opt/wildfly/bin/appclient.sh \
  /opt/wildfly/bin/domain.sh \
  /opt/wildfly/bin/domain.bat \
  /opt/wildfly/bin/jboss-cli-logging.properties \
  /opt/wildfly/.installation \
  /opt/wildfly/modules/system/layers/base/org/wildfly/extension/ejb3/resources 2>/dev/null || true && \
  apk del curl tar && \
  rm -rf /var/cache/apk/*

# ---------- Etapa 2: JRE a medida con jlink ----------------------------------
FROM eclipse-temurin:21-jdk-alpine AS jre-builder

# Módulos JDK necesarios para WildFly (incluye jdk.compiler para JSP runtime)
RUN jlink \
  --add-modules java.base,java.logging,java.management,java.management.rmi,java.naming,java.transaction.xa,java.xml,java.desktop,java.instrument,java.security.jgss,java.security.sasl,java.sql,java.sql.rowset,java.compiler,java.scripting,java.net.http,java.rmi,java.datatransfer,jdk.compiler,jdk.zipfs,jdk.unsupported,jdk.management,jdk.management.agent,jdk.crypto.cryptoki,jdk.crypto.ec,jdk.httpserver,jdk.naming.dns,jdk.naming.rmi,java.xml.crypto,java.prefs,jdk.charsets,jdk.localedata,jdk.security.auth,jdk.security.jgss \
  --strip-debug --no-header-files --no-man-pages \
  --compress=zip-6 \
  --module-path "${JAVA_HOME}/jmods" \
  --output /opt/jre-slim && \
  # Copiar cacerts para TLS
  cp ${JAVA_HOME}/lib/security/cacerts /opt/jre-slim/lib/security/cacerts

# ---------- Etapa 3: imagen final de runtime ---------------------------------
FROM alpine:3.20

LABEL org.opencontainers.image.title="wildfly-alpine-slim" \
  org.opencontainers.image.description="WildFly 42.0.0.Final on Alpine + custom JRE (jlink)" \
  org.opencontainers.image.source="https://github.com/wildfly/wildfly" \
  org.opencontainers.image.licenses="Apache-2.0"

ENV JBOSS_HOME=/opt/wildfly \
  JAVA_HOME=/opt/jre-slim \
  PATH=/opt/jre-slim/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  WILDFLY_USER=wildfly \
  JAVA_OPTS="-Xms64m -Xmx512m -XX:MaxMetaspaceSize=256m" \
  LANG=C.UTF-8

# Solo bash (scripts de WildFly) y tzdata; sin JDK, sin curl, sin tar
RUN apk add --no-cache bash tzdata && \
  addgroup -S ${WILDFLY_USER} && \
  adduser -S -G ${WILDFLY_USER} -h ${JBOSS_HOME} -s /bin/bash ${WILDFLY_USER} && \
  rm -rf /var/cache/apk/*

# JRE a medida (sin JDK completo) — propiedad root (no modificable por wildfly)
COPY --from=jre-builder /opt/jre-slim /opt/jre-slim

# WildFly ya limpio — ownership asignado durante la copia (sin capa duplicada por chown)
COPY --from=wildfly-builder --chown=wildfly:wildfly /opt/wildfly ${JBOSS_HOME}

RUN mkdir -p ${JBOSS_HOME}/standalone/data \
  ${JBOSS_HOME}/standalone/log \
  ${JBOSS_HOME}/standalone/deployments && \
  chown wildfly:wildfly ${JBOSS_HOME}/standalone/data \
  ${JBOSS_HOME}/standalone/log \
  ${JBOSS_HOME}/standalone/deployments

USER ${WILDFLY_USER}

EXPOSE 8080 8443 9990 9993

CMD ["sh", "-c", "${JBOSS_HOME}/bin/standalone.sh -b 0.0.0.0 -bmanagement 0.0.0.0"]
