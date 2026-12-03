# Dockerfile para servir os 7 front-ends estáticos compilados via Nginx Alpine (SW-08)
FROM nginx:1.30-alpine

# Criação de usuário não-root e atualização de segurança dos pacotes Alpine (SW-01, R12, RNF-26)
RUN apk upgrade --no-cache && \
    touch /var/run/nginx.pid && \
    chown -R nginx:nginx /var/run/nginx.pid /var/cache/nginx /var/log/nginx /etc/nginx/conf.d

COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY apps/ /usr/share/nginx/html/

USER nginx

EXPOSE 80

CMD ["nginx", "-g", "daemon off;"]
