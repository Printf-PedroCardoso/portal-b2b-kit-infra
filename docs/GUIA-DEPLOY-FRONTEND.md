# Guia Rápido de Deploy na AWS — Equipe de UX/UI (Frontend)

Este guia explica como publicar o frontend do Portal B2B ([`HugoParzival007/portal-b2b-UI-UX`](https://github.com/HugoParzival007/portal-b2b-UI-UX)) no ambiente de **Integração (AWS)** com deploy 100% automático via **GitHub Actions** (incluindo scan Trivy 0 CRITICAL e Rolling Update via SSM).

---

## 1. Como o Frontend roda na AWS

- **`SERVICE_NAME`:** `frontends`
- **Porta do container:** `80` (fora da faixa `8101`–`8109` dos microsserviços)
- **Roteamento no ALB / Gateway:**
  - `/api/v1/*` e `/.well-known/jwks.json` → encaminhados aos 9 microsserviços de backend
  - `/health`, `/health/live`, `/health/ready` e `/version` → respondidos pelo Gateway / `health-aggregator`
  - `/`, os 7 subcaminhos oficiais (`/usuarios/`, `/produtos/`, `/fornecimentos/`, `/demanda/`, `/negociacao/`, `/pedidos/`, `/logistica/`, com redirect `301` automático sem barra final) e todas as demais rotas SPA (`/dashboard`, `/mercado/...`, `/fretes/...`) → encaminhados ao container `frontends:80`
- **Integração com APIs sem CORS:** como o frontend e as APIs ficam no **mesmo domínio do ALB**, todas as chamadas aos microsserviços devem usar **caminhos relativos** (ex.: `fetch('/api/v1/produtos')`, `fetch('/api/v1/fornecimentos')`, `fetch('/api/v1/auth/login')`) — nunca `localhost` fixo.

---

## 2. Arquivos necessários na raiz do repositório `portal-b2b-UI-UX`

Assumindo que a versão de produção está em `projeto-final/public/` (SPA estática), crie os 3 arquivos abaixo na raiz do repositório:

### a) `nginx.conf`
Garante que recarregar qualquer rota SPA (`/dashboard`, `/pedidos`, `/fornecimentos`, etc.) redirecione para `/index.html`:

```nginx
server {
    listen 80;
    server_name _;
    root /usr/share/nginx/html;
    index index.html;

    location = /health {
        return 200 '{"status":"UP"}';
        add_header Content-Type application/json;
    }

    location / {
        try_files $uri $uri/ /index.html;
    }
}
```

### b) `Dockerfile`
Serve os arquivos estáticos de `projeto-final/public/` na porta `80` com Nginx Alpine:

```dockerfile
FROM nginx:1.30-alpine
RUN apk upgrade --no-cache
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY projeto-final/public/ /usr/share/nginx/html/
EXPOSE 80
CMD ["nginx", "-g", "daemon off;"]
```

> **Atenção (`RNF-26`):** utilize `nginx:1.30-alpine` + `apk upgrade --no-cache` para garantir **0 vulnerabilidades CRITICAL** na etapa do Trivy do workflow.

> **Obs.:** se preferirem servir com `node projeto-final/server.js` em vez de Nginx, alterem o host de `127.0.0.1` para `0.0.0.0`, escutem na porta `80` e exponham `GET /health` retornando HTTP `200`.

### c) `.github/workflows/deploy.yml`
Copie [`docs/templates/deploy-microservico.yml`](templates/deploy-microservico.yml) para `.github/workflows/deploy.yml` e altere **apenas** a linha `SERVICE_NAME`:

```yaml
env:
  SERVICE_NAME: frontends
  AWS_REGION: us-east-2
  ENVIRONMENT: integracao
```

---

## 3. Teste local antes do push

```bash
docker build -t portal-b2b-frontends:teste .
docker run --rm -p 8080:80 portal-b2b-frontends:teste
```

Acesse `http://localhost:8080/dashboard` e verifique se a navegação e o F5 (recarregar página) funcionam normalmente.

---

## 4. Ativação do deploy automático

1. Solicite à Equipe de Infraestrutura os Secrets `AWS_ACCESS_KEY_ID` e `AWS_SECRET_ACCESS_KEY` e cadastre-os em **Settings → Secrets and variables → Actions** no repositório `portal-b2b-UI-UX`.
2. Faça `git push` na branch `main` (ou execute manualmente em **Actions → Deploy Microsservico (AWS) → Run workflow**).
3. Acompanhe o status e os logs do container direto na aba **Actions**. Assim que ficar verde, o portal já estará no ar no endereço raiz do ALB (`https://<ALB_DNS>/`).
