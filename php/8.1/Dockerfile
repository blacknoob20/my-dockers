# =====================================================================
# ADVERTENCIA: IMAGEN CONGELADA (EOL) - SOLO DESARROLLO LOCAL
# ---------------------------------------------------------------------
# Esta imagen usa php:8.1-fpm-alpine, una rama PHP al final de su
# soporte de seguridad. NO usar en producción ni exponer a Internet,
# LAN o redes compartidas.
#
# Riesgo conocido:
#   - CVE-2026-109618: RCE sin autenticación vía corrupción por OOM
#     (memory_limit). CVSS 9.2, en el catálogo KEV de CISA.
#   - CVE-2026-109619: RCE sin autenticación vía estado global
#     obsoleto (stale state) entre peticiones del mismo worker.
#   - Tampoco incluye la ronda de seguridad de noviembre de 2026
#     (18 CVEs, incluida request smuggling en PHP-FPM).
#
# Solo consta el backport mínimo de oct-2026 para 8.1; esta rama no
# aparece en la ronda de noviembre de 2026 (8.2.36 / 8.3.37 /
# 8.4.28 / 8.5.13), así que un rebuild no garantiza el parche.
# Verificado 2026-12-10: php:8.1-fpm-alpine = PHP 8.1.34 (Dec 2025),
# sin backport oct/nov 2026 en el tag: queda congelada solo-dev.
# Verifica siempre la versión real con:
#   docker run --rm <imagen> php -v
# Para el desarrollo diario prefiere php/8.2/Dockerfile; deja esta
# imagen solo para probar las apps legacy que requieran PHP 8.1.
#
# Uso permitido: solo en local, puertos bindeados a 127.0.0.1,
# nada de `php -S` en 0.0.0.0, y apagar el contenedor al terminar
# (docker compose down). Para cualquier uso fuera de tu máquina,
# migra la app a una rama parcheada.
#
# Última revisión: 2026-12-10
# =====================================================================

FROM php:8.1-fpm-alpine AS oci_instant_client

# Instalar dependencias necesarias para compilación y Oracle Instant Client
RUN apk update && apk add --no-cache \
  autoconf \
  automake \
  gcc \
  g++ \
  make \
  linux-headers \
  libaio \
  libnsl \
  libzip-dev \
  libxml2-dev \
  libpng-dev \
  postgresql-dev \
  openldap-dev \
  zip \
  curl \
  bash \
  && ln -sf /usr/lib/libnsl.so.3.0.0 /usr/lib/libnsl.so.1

# Crear carpetas para Oracle Instant Client
RUN mkdir -p /opt/oracle/client/11.2/network/admin

# Copiar los ZIPs del Instant Client (asegúrate que estén en ./oracle_client/)
COPY ./oracle_client/instantclient-basic-linux.x64-11.2.0.4.0.zip /opt/oracle/client/
COPY ./oracle_client/instantclient-sdk-linux.x64-11.2.0.4.0.zip /opt/oracle/client/

ENV ORACLE_HOME=/opt/oracle/client/11.2
ENV LD_LIBRARY_PATH=$ORACLE_HOME
ENV PATH="$ORACLE_HOME:$PATH"

# Descomprimir Instant Client y SDK, mover archivos y crear enlaces simbólicos
RUN unzip /opt/oracle/client/instantclient-basic-linux.x64-11.2.0.4.0.zip -d /opt/oracle/client && \
  unzip /opt/oracle/client/instantclient-sdk-linux.x64-11.2.0.4.0.zip -d /opt/oracle/client && \
  mv /opt/oracle/client/instantclient_11_2/* $ORACLE_HOME/ && \
  rm -rf /opt/oracle/client/instantclient_11_2 && \
  rm -f /opt/oracle/client/instantclient-basic-linux.x64-11.2.0.4.0.zip /opt/oracle/client/instantclient-sdk-linux.x64-11.2.0.4.0.zip && \
  ln -sf $ORACLE_HOME/libclntsh.so.11.1 $ORACLE_HOME/libclntsh.so && \
  ln -sf $ORACLE_HOME/libocci.so.11.1 $ORACLE_HOME/libocci.so

# Instalar PHP extensions necesarias y Xdebug
RUN apk add --no-cache --virtual .build-deps $PHPIZE_DEPS && \
  pecl install xdebug && \
  docker-php-ext-enable xdebug && \
  docker-php-ext-configure oci8 --with-oci8=instantclient,$ORACLE_HOME && \
  docker-php-ext-configure pdo_oci --with-pdo-oci=instantclient,$ORACLE_HOME && \
  docker-php-ext-install -j$(nproc) oci8 pdo_oci zip soap calendar gd ldap pdo_mysql pdo_pgsql opcache && \
  apk del .build-deps

# Etapa final: imagen optimizada
FROM php:8.1-fpm-alpine

# Copiar Oracle Instant Client y extensiones PHP compiladas
COPY --from=oci_instant_client /opt/oracle/client/11.2/ /opt/oracle/client/11.2/
COPY --from=oci_instant_client /usr/local/lib/php/extensions/ /usr/local/lib/php/extensions/
COPY --from=oci_instant_client /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini /usr/local/etc/php/conf.d/

ENV ORACLE_HOME=/opt/oracle/client/11.2
ENV LD_LIBRARY_PATH=$ORACLE_HOME
ENV PATH="$ORACLE_HOME:$PATH"

# Instalar dependencias runtime necesarias
RUN apk update && apk add --no-cache \
  libzip-dev \
  libpng-dev \
  openldap-dev \
  libnsl \
  libaio \
  libpq && \
  ln -sf /usr/lib/libnsl.so.3.0.0 $ORACLE_HOME/libnsl.so.1

# Habilitar extensiones PHP
RUN docker-php-ext-enable zip soap calendar gd ldap oci8 pdo_oci pdo_mysql pdo_pgsql opcache xdebug

# Configurar Xdebug con valores fijos para evitar problemas con variables de entorno
RUN echo "xdebug.mode=debug" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini && \
  echo "xdebug.client_host=host.docker.internal" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini && \
  echo "xdebug.client_port=9003" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini && \
  echo "xdebug.start_with_request=yes" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini && \
  echo "xdebug.discover_client_host=0" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini && \
  echo "xdebug.log=/tmp/xdebug/xdebug.log" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini && \
  echo "xdebug.log_level=7" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini

# Crear directorio y archivo de log para Xdebug con permisos adecuados
RUN mkdir -p /tmp/xdebug && \
  touch /tmp/xdebug/xdebug.log && \
  chmod 777 /tmp/xdebug /tmp/xdebug/xdebug.log

# Copiar archivos ini personalizados si los tienes
COPY ./ini/* $PHP_INI_DIR/conf.d/

# Cambiar php.ini-development a php.ini para usar configuración base
RUN mv "$PHP_INI_DIR/php.ini-development" "$PHP_INI_DIR/php.ini"
