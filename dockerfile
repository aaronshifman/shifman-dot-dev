# syntax=docker/dockerfile:1
FROM alpine:3.25@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc AS build

# renovate: datasource=github-tags depName=nginx/nginx extractVersion=^release-(?<version>.+)$
ARG NGINX_VERSION=1.29.6

RUN apk add --no-cache build-base linux-headers gnupg

COPY docker/keys/ /keys/

WORKDIR /src

# grab nginx + validate the signature
RUN set -eux; \
  gpg --dearmor < /keys/nginx.asc > /keys/nginx.gpg; \
  wget -q https://nginx.org/download/nginx-${NGINX_VERSION}.tar.gz; \
  wget -q https://nginx.org/download/nginx-${NGINX_VERSION}.tar.gz.asc; \
  gpgv --keyring /keys/nginx.gpg nginx-${NGINX_VERSION}.tar.gz.asc nginx-${NGINX_VERSION}.tar.gz; \
  tar -xf nginx-${NGINX_VERSION}.tar.gz

WORKDIR /src/nginx-${NGINX_VERSION}

# disable basically everything
RUN ./configure \
  --prefix=/usr/local/nginx \
  --with-cc-opt="-O2 -fPIE -fstack-protector-strong -fstack-clash-protection -D_FORTIFY_SOURCE=2" \
  --with-ld-opt="-static-pie -Wl,-z,relro,-z,now" \
  --without-pcre \
  --without-http-cache \
  --with-http_gzip_static_module \
  --without-http_gzip_module \
  --without-http_rewrite_module \
  --without-http_charset_module \
  --without-http_ssi_module \
  --without-http_userid_module \
  --without-http_access_module \
  --without-http_auth_basic_module \
  --without-http_mirror_module \
  --without-http_autoindex_module \
  --without-http_geo_module \
  --without-http_map_module \
  --without-http_split_clients_module \
  --without-http_referer_module \
  --without-http_proxy_module \
  --without-http_fastcgi_module \
  --without-http_uwsgi_module \
  --without-http_scgi_module \
  --without-http_grpc_module \
  --without-http_memcached_module \
  --without-http_limit_conn_module \
  --without-http_limit_req_module \
  --without-http_empty_gif_module \
  --without-http_browser_module \
  --without-http_upstream_hash_module \
  --without-http_upstream_ip_hash_module \
  --without-http_upstream_least_conn_module \
  --without-http_upstream_random_module \
  --without-http_upstream_keepalive_module \
  --without-http_upstream_zone_module && \
  make -j"$(nproc)" && \
  make install && \
  strip /usr/local/nginx/sbin/nginx

# this should be a minimal fs for nginx?
RUN mkdir -p /rootfs/etc /rootfs/tmp/nginx && \
  echo 'nginx:x:1000:1000:nginx:/nonexistent:/sbin/nologin' > /rootfs/etc/passwd && \
  echo 'nginx:x:1000:' > /rootfs/etc/group

COPY nginx.conf /usr/local/nginx/conf/nginx.conf
RUN mkdir -p /tmp/nginx && /usr/local/nginx/sbin/nginx -t -e stderr

COPY public/ /site/
RUN find /site -type f \( -name '*.html' -o -name '*.css' -o -name '*.js' -o -name '*.json' \
  -o -name '*.xml' -o -name '*.svg' -o -name '*.txt' \) -exec gzip -9 -k -n {} +

FROM scratch

COPY --from=build /rootfs/etc/ /etc/
COPY --from=build --chown=1000:1000 /rootfs/tmp/ /tmp/
COPY --from=build /usr/local/nginx/sbin/nginx /usr/local/nginx/sbin/nginx
COPY --from=build /usr/local/nginx/conf/mime.types /usr/local/nginx/conf/
COPY --from=build /usr/local/nginx/conf/nginx.conf /usr/local/nginx/conf/
COPY --from=build /site/ /usr/local/nginx/html/

USER 1000:1000
EXPOSE 8080
STOPSIGNAL SIGQUIT

ENTRYPOINT ["/usr/local/nginx/sbin/nginx"]
CMD ["-e", "stderr", "-g", "daemon off;"]
