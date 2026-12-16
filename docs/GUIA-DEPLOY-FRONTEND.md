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
- **Endereço oficial HTTPS (AWS `integracao`):** `https://portal-b2b.printf-pedro.com.br` (certificado ACM válido).
- **Integração com APIs sem CORS e proxies internos:** como o frontend e as APIs ficam no **mesmo domínio**, chamadas do navegador devem usar **caminhos relativos** (ex.: `fetch('/api/v1/produtos')`, `fetch('/api/v1/auth/login')`). Quando o servidor interno do container `frontends` precisar chamar APIs server-side dentro da AWS sem passar pelo ALB, utilize o gateway interno (`http://gateway:8080/api/v1/...`) ou as variáveis já injetadas no container (`AUTH_MODE=identity`, `SESSION_SECRET`, `IDENTITY_BASE_URL=http://usuarios-service:8101`, `PRODUTOS_BASE_URL=http://produtos-service:8102`, `FORNECIMENTOS_BASE_URL=http://fornecimentos-service:8103`, `DEMANDA_BASE_URL=http://demanda-service:8104`, `MERCADO_BASE_URL=http://mercado-service:8105`, `NEGOCIACAO_BASE_URL=http://negociacao-service:8106`, `PEDIDOS_BASE_URL=http://pedidos-service:8107`, `LOGISTICA_BASE_URL=http://logistica-service:8108` e `TRANSPORTADORAS_BASE_URL=http://transportadoras-service:8109`).

---

## 2. Contrato de Container e Pipeline no Repositório `portal-b2b-UI-UX`

A escolha de tecnologia, estrutura de pastas e arquitetura interna da aplicação web (SPA estática, SSR ou servidor BFF) é de responsabilidade exclusiva da equipe de UX/UI no repositório [`HugoParzival007/portal-b2b-UI-UX`](https://github.com/HugoParzival007/portal-b2b-UI-UX).

Para que o deploy automático e o roteamento pela Infraestrutura funcionem corretamente, o repositório precisa atender apenas ao **contrato de borda e container** abaixo:

### a) `Dockerfile` (na raiz ou via `DOCKERFILE_PATH` / `BUILD_CONTEXT`)
1. **Escuta de rede:** o processo principal do container deve escutar em **`0.0.0.0:80`** (`EXPOSE 80`).
2. **Healthcheck (`GET /`):** o `docker-compose.aws.yml` e o `aws-deploy-service.sh` validam **`GET http://127.0.0.1:80/`** usando `wget` ou `curl` dentro do container. Garanta que `GET /` responda sem erro (`2xx` ou `3xx`) e que `wget` ou `curl` esteja disponível na imagem final.
3. **Segurança de imagem (`RNF-26`):** utilize imagem base com versão fixa (sem `:latest`) e sem vulnerabilidades `CRITICAL` corrigíveis (o workflow bloqueia o push se o Trivy detectar `CRITICAL`).
4. **Configuração via ambiente:** leia endereços internos de APIs e modo de autenticação das variáveis injetadas pelo Compose listadas na Seção 1 (nunca use `localhost` fixo para outros containers).

### b) `.github/workflows/deploy.yml`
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

Confirme que `curl -i http://localhost:8080/` retorna status `2xx` ou `3xx` e que a navegação nas rotas do portal funciona normalmente.

---

## 4. Ativação do deploy automático

1. Solicite à Equipe de Infraestrutura os Secrets `AWS_ACCESS_KEY_ID` e `AWS_SECRET_ACCESS_KEY` e cadastre-os em **Settings → Secrets and variables → Actions** no repositório `portal-b2b-UI-UX`.
2. Faça `git push` na branch `main` (ou execute manualmente em **Actions → Deploy Microsservico (AWS) → Run workflow**).
3. Acompanhe o status e os logs do container direto na aba **Actions**. Assim que ficar verde, o portal já estará no ar em `https://portal-b2b.printf-pedro.com.br/`.
