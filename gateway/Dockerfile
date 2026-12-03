FROM nginx:1.26-alpine

RUN apk add --no-cache openssl curl && \
    mkdir -p /etc/nginx/certs /etc/nginx/upstreams && \
    openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
      -keyout /etc/nginx/certs/selfsigned.key \
      -out /etc/nginx/certs/selfsigned.crt \
      -subj "/CN=localhost/O=Portal B2B PoC" && \
    touch /var/run/nginx.pid && \
    chown -R nginx:nginx /var/run/nginx.pid /var/cache/nginx /var/log/nginx /etc/nginx

COPY nginx.conf /etc/nginx/nginx.conf
COPY common_routes.conf /etc/nginx/common_routes.conf
COPY upstreams/default.conf /etc/nginx/upstreams/default.conf

USER nginx

EXPOSE 8080 8443

HEALTHCHECK --interval=10s --timeout=3s --start-period=5s --retries=3 \
  CMD curl -fsS http://127.0.0.1:8080/health/live || exit 1

CMD ["nginx", "-g", "daemon off;"]
