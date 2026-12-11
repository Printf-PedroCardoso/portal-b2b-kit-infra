# Guia Rápido de Deploy na AWS — Equipes de Microsserviços

Este guia explica como colocar seu microsserviço no ar no ambiente de **Integração (AWS)** sem precisar instalar AWS CLI nem acessar os servidores manualmente.

O deploy é 100% automático via **GitHub Actions**: ao dar `git push` na branch `main` do repositório do seu serviço, a imagem Docker é construída, verificada contra vulnerabilidades críticas com **Trivy (0 CRITICAL — `RNF-26`)**, enviada ao **Amazon ECR** (tag imutável — `INF-09`) e atualizada sequencialmente via **Rolling Update (`app1 → app2` — `RFI-15`, modo ativo-ativo)**.

---

## 1. Requisitos Obrigatórios no Repositório do seu Serviço

Antes de ativar o deploy, garanta que o seu repositório atende aos 4 pontos abaixo:

1. **`Dockerfile` no repositório** (na raiz ou em subdiretório configurado via `DOCKERFILE_PATH` / `BUILD_CONTEXT` nos monorepos) que suba a aplicação escutando em `0.0.0.0` na porta oficial do seu serviço (com imagem base sem vulnerabilidades `CRITICAL` no Trivy):

   | Serviço (`SERVICE_NAME`) | Porta | Prefixos no Gateway | Repositório Oficial |
   |---|:---:|---|---|
   | `usuarios-service` | `8101` | `/api/v1/auth/`, `/api/v1/tenants`, `/api/v1/users/`, `/api/v1/economic-groups`, `/api/v1/platform/`, `/api/v1/usuarios`, `/.well-known/jwks.json` | [`Matheus-Allvz/Identity-Service`](https://github.com/Matheus-Allvz/Identity-Service) |
   | `produtos-service` | `8102` | `/api/v1/produtos` | [`davicalvarenga/Sistema-MicServ-SD`](https://github.com/davicalvarenga/Sistema-MicServ-SD) |
   | `fornecimentos-service` | `8103` | `/api/v1/fornecimentos` | [`davicalvarenga/Sistema-MicServ-SD`](https://github.com/davicalvarenga/Sistema-MicServ-SD) |
   | `demanda-service` | `8104` | `/api/v1/demandas` | [`LuccaStuart/portal-b2b-compra-demanda`](https://github.com/LuccaStuart/portal-b2b-compra-demanda) |
   | `mercado-service` | `8105` | `/api/v1/mercado` | [`brunnoalexcson/portal-b2b-mercado-negociacao-pedidos`](https://github.com/brunnoalexcson/portal-b2b-mercado-negociacao-pedidos) |
   | `negociacao-service` | `8106` | `/api/v1/negociacoes` | [`brunnoalexcson/portal-b2b-mercado-negociacao-pedidos`](https://github.com/brunnoalexcson/portal-b2b-mercado-negociacao-pedidos) |
   | `pedidos-service` | `8107` | `/api/v1/pedidos` | [`brunnoalexcson/portal-b2b-mercado-negociacao-pedidos`](https://github.com/brunnoalexcson/portal-b2b-mercado-negociacao-pedidos) |
   | `logistica-service` | `8108` | `/api/v1/logistica` | [`ArrozbR/portal-b2b-logistica-transporte`](https://github.com/ArrozbR/portal-b2b-logistica-transporte) |
   | `transportadoras-service` | `8109` | `/api/v1/transportadoras` | [`ArrozbR/portal-b2b-logistica-transporte`](https://github.com/ArrozbR/portal-b2b-logistica-transporte) |

2. **Ler configurações por variáveis de ambiente** (nunca deixar `localhost` fixo no código). A infraestrutura (`docker-compose.aws.yml`) injeta automaticamente no seu container:
   - **Banco de Dados (PostgreSQL 17 — `zzMaverick/BDSD`):** `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_USER`, `DB_PASSWORD`, `DB_SCHEMA`, `DATABASE_URL` (com `sslmode=require`), `PGSSLMODE=require`, `DB_SSLMODE=require`, `DB_POOL_MIN=1`, `DB_POOL_MAX=5`
   - **Mensageria (Redpanda):** `KAFKA_BOOTSTRAP_SERVERS` (e alias `KAFKA_BOOTSTRAP`), `SCHEMA_REGISTRY_URL`, `KAFKA_SECURITY_PROTOCOL`, `KAFKA_SASL_MECHANISM`, `KAFKA_SASL_USERNAME` / `KAFKA_SASL_PASSWORD` (usuário dedicado `svc_<servico>` quando provisionado, com fallback para superuser), `KAFKA_SSL_CAFILE` (CA PEM montada em `/etc/portal-certs/ca.crt`)
   - **Redis:** `REDIS_HOST`, `REDIS_PORT`, `REDIS_PASSWORD`
   - **Autenticação (RS256/JWKS + fallback HS256):** `IDENTITY_BASE_URL`, `JWKS_URL`, `JWT_JWKS_URL`, `JWT_ISSUER`, `JWT_AUDIENCE`, `ACCESS_TOKEN_EXPIRE_MINUTES` *(nos serviços ainda em transição, também `JWT_SECRET_KEY` e `JWT_ALGORITHM`; `usuarios-service` e `demanda-service` operam estritamente em RS256/JWKS, sem `JWT_SECRET_KEY`)*
   - **Observabilidade (OTel/X-Ray):** `OTEL_SERVICE_NAME`, `OTEL_EXPORTER_OTLP_ENDPOINT=http://adot-collector:4318`, `OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf` (ver [`docs/GUIA-OBSERVABILIDADE-GRUPOS.md`](GUIA-OBSERVABILIDADE-GRUPOS.md))
   - **Serviço:** `SERVICE_NAME`, `PORT`, `ENVIRONMENT`, `APP_VERSION`, `NODE_NAME`

3. **Endpoints técnicos obrigatórios:**
   - `GET /health` e `GET /health/live` → retornam HTTP `200`
   - `GET /health/ready` → retorna HTTP `200` quando PostgreSQL e Redpanda estiverem acessíveis (e `503` caso contrário)
   - `GET /metrics` → métricas Prometheus reais (coletadas pelo ADOT Collector a cada 60 s)

4. **Testar o build Docker localmente antes do push:**
   ```bash
   docker build -t meu-servico:teste .
   ```

---

## 2. Como Ativar o Deploy Automático (Passo Único)

1. Copie o arquivo modelo [`docs/templates/deploy-microservico.yml`](templates/deploy-microservico.yml) para **`.github/workflows/deploy.yml`** no repositório do seu microsserviço.
2. Abra `.github/workflows/deploy.yml` e altere a linha `SERVICE_NAME` para o nome exato do seu serviço (e, em **monorepos** com mais de 1 serviço, crie um workflow por serviço ajustando também `DOCKERFILE_PATH` e `BUILD_CONTEXT`):
   ```yaml
   env:
     SERVICE_NAME: produtos-service # <-- troque pelo seu
     DOCKERFILE_PATH: Dockerfile    # <-- opcional para monorepos
     BUILD_CONTEXT: .               # <-- opcional para monorepos
   ```
3. Confirme com a Equipe de Infraestrutura que os Secrets `AWS_ACCESS_KEY_ID` e `AWS_SECRET_ACCESS_KEY` já estão configurados no seu repositório.
4. Faça `git push` para a branch `main` (ou clique em **Actions → Deploy Microsservico (AWS) → Run workflow**).

---

## 3. Como Acompanhar e Ver Logs

1. Acesse a aba **Actions** do seu repositório no GitHub e abra a execução mais recente.
2. No passo **"Varredura de vulnerabilidades com Trivy — 0 CRITICAL (RNF-26)"**, confirme que a imagem não possui CVEs `CRITICAL` corrigíveis (se houver, atualize a imagem base ou dependências).
3. No passo **"Rolling Update sequencial via AWS SSM (app1 -> valida saude -> app2) (RFI-15)"**, o workflow exibe:
   - Status do container e validação de saúde em `app1` e, em seguida, em `app2` (ambas ativas em modo ativo-ativo)
   - Se `app1` falhar, o rolling update aborta imediatamente sem derrubar `app2`, exibindo o traceback nos logs
4. Assim que ficar verde, teste sua API usando o **domínio oficial HTTPS com certificado ACM** (HTTP porta 80 redireciona `301` para HTTPS; acesso direto pelo DNS cru do ALB retorna `403` por proteção de `Host` header):
   ```bash
   curl -i https://portal-b2b.printf-pedro.com.br/api/v1/produtos/...
   ```
