# =====================================================================
# ADVERTENCIA: IMAGEN CONGELADA (EOL) - SOLO DESARROLLO LOCAL
# ---------------------------------------------------------------------
# Esta imagen usa php:5.6-fpm-alpine, una rama PHP sin soporte
# de seguridad activo. NO usar en producción ni exponer a Internet,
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
# Rama EOL desde diciembre de 2018. Sin parche publicado para las
# CVEs de oct/nov de 2026 en esta rama: asume la imagen vulnerable.
# Verificado 2026-12-10: php:5.6-fpm-alpine = PHP 5.6.40 (Jan 2019).
# Reconstruirla NO la parchea: el tag base está congelado y no
# recibe actualizaciones de seguridad. Verifica siempre con:
#   docker run --rm <imagen> php -v
#
# Uso permitido: solo en local, puertos bindeados a 127.0.0.1,
# nada de `php -S` en 0.0.0.0, y apagar el contenedor al terminar
# (docker compose down). Para cualquier uso fuera de tu máquina,
# migra la app a una rama parcheada (ver php/8.2/Dockerfile).
#
# Última revisión: 2026-12-10
# =====================================================================

FROM php:5.6-fpm-alpine AS oci_instant_client

RUN mkdir -p /opt/oracle/client/minify
RUN mkdir -p /opt/oracle/client/11.2/network/admin
RUN apk update && apk add --no-cache --virtual .build-deps $PHPIZE_DEPS \
  autoconf \
  automake \
  coreutils \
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
  bash

COPY ./oracle_client/* /opt/oracle/client/

ENV ORACLE_HOME=/opt/oracle/client/11.2
ENV LD_LIBRARY_PATH=$ORACLE_HOME
ENV PATH="$ORACLE_HOME:$PATH"

RUN \
  unzip /opt/oracle/client/instantclient-basic-linux.x64-11.2.0.4.0.zip -d /opt/oracle/client &&\
  cp /opt/oracle/client/instantclient_11_2/* /opt/oracle/client/minify &&\
  rm -f\
  /opt/oracle/client/minify/BASIC_README\
  /opt/oracle/client/minify/*.jar &&\
  mv /opt/oracle/client/instantclient_11_2/* $ORACLE_HOME/ &&\
  rm -R -f /opt/oracle/client/instantclient_11_2 &&\
  rm -f /opt/oracle/client/instantclient-basic-linux.x64-11.2.0.4.0.zip &&\
  unzip /opt/oracle/client/instantclient-sdk-linux.x64-11.2.0.4.0.zip -d /opt/oracle/client &&\
  mv /opt/oracle/client/instantclient_11_2/sdk/ $ORACLE_HOME/ &&\
  rm -R -f /opt/oracle/client/instantclient_11_2/ &&\
  rm -f /opt/oracle/client/instantclient-sdk-linux.x64-11.2.0.4.0.zip &&\
  ln -s $ORACLE_HOME/libclntsh.so.11.1 /opt/oracle/client/minify/libclntsh.so &&\
  ln -s $ORACLE_HOME/libocci.so.11.1 /opt/oracle/client/minify/libocci.so &&\
  ln -s $ORACLE_HOME/libclntsh.so.11.1 $ORACLE_HOME/libclntsh.so &&\
  ln -s $ORACLE_HOME/libocci.so.11.1 $ORACLE_HOME/libocci.so

LABEL glibc="Instalación glibc libaio libnsl libzip-dev zip"

RUN apk update &&\
  apk add --no-cache\
  libpq\
  libaio\
  libnsl\
  libzip-dev\
  zip\
  libxml2-dev\
  libpng-dev\
  postgresql-dev\
  openldap-dev &&\
  ln -s /usr/lib/libnsl.so.2.0.0 $ORACLE_HOME/libnsl.so.1 && ln -s /usr/lib/libnsl.so.2.0.0 /usr/lib/libnsl.so.1

LABEL oci8="Instalación PHP 5.6 ext OCI8"

RUN \
  docker-php-ext-configure pdo_pgsql &&\
  docker-php-ext-configure oci8 --with-oci8=instantclient,$ORACLE_HOME &&\
  docker-php-ext-configure pdo_oci --with-pdo-oci=instantclient,$ORACLE_HOME,11.2 &&\
  docker-php-ext-install -j$(nproc) oci8 zip soap calendar gd ldap pdo_oci pdo_mysql pdo_pgsql
RUN pecl install xdebug-2.5.5 && docker-php-ext-enable xdebug
RUN apk del .build-deps

FROM php:5.6-fpm-alpine

COPY --from=oci_instant_client /opt/oracle/client/minify/ /opt/oracle/client/11.2/
COPY --from=oci_instant_client /usr/local/lib/php/extensions/ /usr/local/lib/php/extensions/
COPY --from=oci_instant_client /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini /usr/local/etc/php/conf.d/

ENV ORACLE_HOME=/opt/oracle/client/11.2
ENV LD_LIBRARY_PATH=$ORACLE_HOME
ENV PATH="$ORACLE_HOME:$PATH"

RUN apk update &&\
  apk add --no-cache\
  libzip-dev\
  libpng-dev\
  openldap-dev\
  libnsl\
  libaio\
  libpq &&\
  ln -s /usr/lib/libnsl.so.2.0.0 $ORACLE_HOME/libnsl.so.1 && ln -s /usr/lib/libnsl.so.2.0.0 /usr/lib/libnsl.so.1

RUN docker-php-ext-enable zip soap calendar gd ldap oci8 pdo_oci pdo_mysql pdo_pgsql opcache xdebug

# Configurar Xdebug con valores fijos para evitar problemas con variables de entorno
RUN echo "xdebug.remote_enable = 1" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini && \
  echo "xdebug.remote_autostart = 1" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini && \
  echo "xdebug.remote_host = host.docker.internal" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini && \
  echo "xdebug.remote_port = 9003" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini && \
  echo "xdebug.remote_handler = dbgp" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini && \
  echo "xdebug.idekey = VSCODE" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini && \
  echo "xdebug.remote_log = /var/log/sgpplus/xdebug.log" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini

# Crear directorio y archivo de log para Xdebug con permisos adecuados
RUN mkdir -p /tmp/xdebug && \
  touch /tmp/xdebug/xdebug.log && \
  chmod 777 /tmp/xdebug /tmp/xdebug/xdebug.log

# Copiar archivos ini personalizados si los tienes
COPY ./ini/* $PHP_INI_DIR/conf.d/

# Cambiar php.ini-development a php.ini para usar configuración base
RUN mv "$PHP_INI_DIR/php.ini-development" "$PHP_INI_DIR/php.ini"
