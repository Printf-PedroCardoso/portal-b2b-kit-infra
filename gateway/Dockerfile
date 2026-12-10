# ==============================================================================
# Dockerfile Multi-Stage Não-Root do API Gateway (Nginx) — SW-01, R12, RNF-16
# Estágio 1 gera certificados TLS locais autoassinados (sem manter openssl na
# imagem final); Estágio 2 executa Nginx como usuário não-root (nginx).
# ==============================================================================
FROM alpine:3.24 AS certgen

RUN apk add --no-cache openssl && \
    mkdir -p /certs && \
    openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
      -keyout /certs/selfsigned.key \
      -out /certs/selfsigned.crt \
      -subj "/CN=localhost/O=Portal B2B PoC"

FROM nginx:1.30-alpine AS runner

RUN apk upgrade --no-cache && \
    mkdir -p /etc/nginx/certs /etc/nginx/upstreams && \
    touch /var/run/nginx.pid && \
    chown -R nginx:nginx /var/run/nginx.pid /var/cache/nginx /var/log/nginx /etc/nginx

COPY --from=certgen --chown=nginx:nginx /certs/selfsigned.crt /etc/nginx/certs/selfsigned.crt
COPY --from=certgen --chown=nginx:nginx /certs/selfsigned.key /etc/nginx/certs/selfsigned.key
COPY --chown=nginx:nginx nginx.conf /etc/nginx/nginx.conf
COPY --chown=nginx:nginx common_routes.conf /etc/nginx/common_routes.conf
COPY --chown=nginx:nginx security_headers.conf /etc/nginx/security_headers.conf
COPY --chown=nginx:nginx cors_identity_preflight.conf /etc/nginx/cors_identity_preflight.conf
COPY --chown=nginx:nginx cors_identity_headers.conf /etc/nginx/cors_identity_headers.conf
COPY --chown=nginx:nginx upstreams/default.conf /etc/nginx/upstreams/default.conf

USER nginx

EXPOSE 8080 8443

HEALTHCHECK --interval=10s --timeout=3s --start-period=5s --retries=3 \
  CMD wget -qO- http://127.0.0.1:8080/health/live >/dev/null 2>&1 || exit 1

CMD ["nginx", "-g", "daemon off;"]
