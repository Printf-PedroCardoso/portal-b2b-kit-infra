# Demarcação de Jurisdição da Equipe de Infraestrutura — Portal B2B Distribuído

**Versão:** 1.0  
**Data:** 2026-12-03  
**Emissor:** Equipe de Infraestrutura e DevOps (Pedro Cardoso, Antoniel Brito, Flaelisnanda Dacio)  
**Documento-base:** [`docs/03-REQUISITOS-PORTAL-B2B-v1.0.md`](03-REQUISITOS-PORTAL-B2B-v1.0.md) (Seção 4.3 — *Equipes e propriedade*)

---

## 1. Objetivo

Este documento formaliza **todos os requisitos do Portal B2B que estão fora da jurisdição exclusiva da Equipe de Infraestrutura** — bem como a fronteira exata dos requisitos **compartilhados (interface)** — para:

1. Evitar sobreposição de trabalho ou cobrança indevida de requisitos de outros grupos sobre a Equipe de Infraestrutura (3 integrantes);
2. Deixar explícito **onde termina a entrega da Infraestrutura** e **onde começa a responsabilidade de cada equipe** (Banco de Dados, Autenticação, Domínios, UX/UI, Teste e Coordenação);
3. Servir de referência formal junto ao documento de requisitos (`03-REQUISITOS-PORTAL-B2B-v1.0.md`), sem apagar nem reclassificar escopo de nenhum dos 122 requisitos nem dos 14 critérios globais (`CA`).

---

## 2. Resumo Quantitativo da Demarcação (122 Requisitos)

| Classificação quanto à Infraestrutura | Quantidade | Categorias abrangidas |
|---|---:|---|
| **Exclusivos da Infraestrutura** | **45** | `RFI-01..07`, `RFI-10..11`, `RFI-13.1..16`, `INF-01..12`, `RNF-01..04`, `RNF-14`, `RNF-16`, `RNF-19`, `RNF-21..23`, `RNF-29..30`, `RNF-33`, `RNF-35..37`, `RNF-41`, `RNF-43`, `CT-E09` |
| **Compartilhados (Interface Infra ↔ Outros Grupos)** | **18** | `RF-15`, `RFI-12`, `RNF-05..09`, `RNF-11`, `RNF-20`, `RNF-25`, `RNF-26`, `RNF-28`, `RNF-31`, `RNF-32`, `RNF-34`, `RNF-42`, `CT-A07`, `CT-E07` |
| **Estritamente Fora da Jurisdição da Infraestrutura** | **59** | `RF-01..14`, `RF-16..18`, `RFI-08..09.3`, `SW-01..08`, `RNF-10`, `RNF-12..13`, `RNF-15`, `RNF-17..18`, `RNF-24`, `RNF-27`, `RNF-38..40`, `CT-A01..06`, `CT-A08`, `CT-E01..06`, `CT-E08` |
| **Total do Documento de Requisitos** | **122** | 21 RF + 21 RFI + 12 INF + 8 SW + 43 RNF + 17 CT *(+ 14 CA avaliados à parte na Seção 5)* |

> **Nota sobre o `kit-integracao-infraestrutura`:** o kit disponibilizado pela Infraestrutura inclui boilerplates em `services/`, arquivos de banco em `database/` e páginas exemplo em `frontends/` apenas como **aceleradores locais**. A existência desses arquivos no repositório do kit **não transfere** para a Equipe de Infraestrutura a propriedade dos requisitos de domínio, banco de dados, autenticação, front-end ou testes independentes.

---

## 3. Catálogo Completo de Requisitos FORA da Jurisdição da Infraestrutura (59 Requisitos)

### 3.1 Jurisdição do Grupo de Banco de Dados (11 requisitos)

Conforme Seção 4.3, o Grupo de Banco de Dados é dono dos servidores `pg-primary` e `pg-replica`, schemas, roles, migrações, backup e restauração.

| ID | Requisito (Resumo) | Prio | Escopo | Por que está fora da Infraestrutura / Fronteira |
|---|---|---|---|---|
| **RFI-08** | PostgreSQL acessível por `app1` e `app2` | M | LOCAL | Infra fornece a rede/VPC e a instância RDS (`INF-06`); operação do banco, schemas e acessibilidade SQL são do Grupo de BD. |
| **RFI-08.1** | 2 servidores PostgreSQL com replicação síncrona (`sync`) | M | REDUZIDO | Na AWS, Infra provisiona RDS Multi-AZ (`INF-06`). A configuração de replicação síncrona PostgreSQL (`pg-primary`/`pg-replica`) e validação de `pg_stat_replication` são do Grupo de BD. |
| **RFI-08.2** | Promoção do servidor secundário (`scripts/promote_replica.sh`, ≤ 60 s, 0 perda) | M | REDUZIDO | Procedimento de failover/promoção PostgreSQL pertence ao Grupo de BD (na AWS é automático via RDS Multi-AZ). |
| **RFI-09.1** | Segregar credencial `portal_admin` | M | LOCAL | Governança da role `portal_admin` pertence ao Grupo de BD. *(Infra garante apenas não injetar `portal_admin` no `.env` dos containers na AWS).* |
| **RFI-09.2** | Segregar credencial `portal_ddl` exclusiva para migrações | M | LOCAL | Definição da role `portal_ddl` e scripts SQL compatíveis sem superuser pertencem ao Grupo de BD. |
| **RFI-09.3** | 1 credencial DML (`svc_*`) por serviço, limitada ao próprio schema | M | LOCAL | Modelagem de schemas e permissões `GRANT`/`REVOKE` no repositório `zzMaverick/BDSD` pertencem ao Grupo de BD. |
| **SW-06** | Migrações versionadas por serviço, executadas por job com `portal_ddl` | M | LOCAL | Versionamento e autoria das migrações pertencem ao Grupo de BD (e equipes de domínio). Infra fornece apenas o canal de disparo SSM na `app1`. |
| **RNF-10** | Pool máximo de 5 conexões ao PostgreSQL por instância de serviço | S | LOCAL | Controle de conexões pertence ao Grupo de BD + Equipes de Domínio. *(Infra apenas injeta `DB_POOL_MAX=5` nas variáveis de ambiente).* |
| **RNF-38** | RPO ≤ 5 min (Point-in-Time Recovery do RDS) | M | SOMENTE-AWS | Infra habilita `backup_retention_period = 7` no Terraform (`INF-06`); validação de RPO e política de recuperação de dados são do Grupo de BD. |
| **RNF-39** | Retenção automática de backups por 7 dias | M | SOMENTE-AWS | Infra declara o parâmetro no módulo `rds` (`INF-06`); governança e auditoria dos backups são do Grupo de BD. |
| **RNF-40** | Teste de restauração (`pg_dump` → banco novo com contagem idêntica) | M | REDUZIDO | Script e validação de integridade/contagem de linhas por tabela são responsabilidade do Grupo de BD. |

---

### 3.2 Jurisdição do Grupo de Autenticação — Equipe A (7 requisitos)

Conforme Seção 4.3, a Equipe A é dona do `usuarios-service`, do front-end `/usuarios/`, do tópico `empresa_cadastrada`, da emissão/validação JWT e da segurança de identidade/acesso.

| ID | Requisito (Resumo) | Prio | Escopo | Fronteira |
|---|---|---|---|---|
| **RF-01** | Cadastrar e manter empresas (CNPJ único → 409, `empresa_cadastrada`) | M | LOCAL | Regra de negócio do `usuarios-service`. |
| **RF-02.1** | Gerenciar usuários vinculados a empresa (hash argon2/bcrypt, desativado → 401) | M | LOCAL | Implementação interna do `usuarios-service`. |
| **RF-02.2** | Gerenciar perfis (`comprador`, `fornecedor`, `transportadora`, `admin`) e RBAC (403) | M | LOCAL | Implementação da Equipe A + uso da biblioteca JWT/RBAC nos demais serviços. |
| **RNF-17** | Autenticação por JWT (access 15 min, refresh 8 h, expirado → 401, RS256 — `D-12`) | M | LOCAL | Emissão, validação, rotação de chaves JWKS e uso da denylist Redis pertencem à Equipe A. *(Infra apenas fornece o Redis na EC2 `msg` e o segredo no Secrets Manager).* |
| **RNF-18** | Autorização por papéis (RBAC: matriz perfil × endpoint → 403) | M | LOCAL | Aplicação nos endpoints pertence à Equipe A e às equipes de domínio. |
| **RNF-24** | Trilha de auditoria (`audit_log`, sem `UPDATE`/`DELETE` para role DML) | S | REDUZIDO | Gravação de auditoria pertence à Equipe A + Domínios (`pedidos`, `logistica`); bloqueio DDL (`REVOKE UPDATE, DELETE`) pertence ao Grupo de BD (`D-15`). |
| **RNF-27** | Conformidade LGPD (inventário de dados pessoais, anonimização, logs sem e-mail/senha) | S | REDUZIDO | Inventário, endpoint de anonimização e sanitização de logs pertencem à Equipe A + Equipes de Domínio (`D-15`). |

---

### 3.3 Jurisdição dos Grupos de Microsserviços de Domínio (39 requisitos)

#### a) Requisitos Funcionais Específicos de Domínio (16 requisitos)

| Grupo Dono | IDs | Escopo de responsabilidade |
|---|---|---|
| **Fornecimento e Produtos** | `RF-03`, `RF-04` | Catálogo de produtos, ofertas de fornecimento, controle de estoque e tópicos `produto_cadastrado`, `fornecimento_criado`, `estoque_atualizado`. |
| **Compra e Demanda** | `RF-05.1`, `RF-05.2` | Demanda pontual, demanda recorrente e tópicos `demanda_criada`, `demanda_recorrente_gerada`. *(Backlog `BL-01` a `BL-07` permanece fora do escopo — `D-18`).* |
| **Mercado, Negociação e Pedidos** | `RF-06`, `RF-07`, `RF-08`, `RF-09`, `RF-10` | Matching Engine, venda direta/leilões, lances, fechamento, geração idempotente de pedidos, máquina de estados/histórico e seus 6 tópicos. |
| **Logística / Transporte** | `RF-11.1`, `RF-11.2`, `RF-12` | Solicitação de frete, cotações das transportadoras, seleção de frete e seus 3 tópicos. |
| **Todas as Equipes de Domínio** | `RF-14`, `RF-16`, `RF-17`, `RF-18` | Publicação de eventos de negócio (`RF-14`), Swagger `/docs` e `/openapi.json` (`RF-16`), `/health` em cada API (`RF-17`) e integração ponta a ponta (`RF-18`). |

#### b) Requisitos de Software e Escalabilidade de Aplicação (9 requisitos)

| ID | Requisito (Resumo) | Dono | Fronteira com a Infraestrutura |
|---|---|---|---|
| **SW-01** | `Dockerfile` multi-stage não-root por serviço | Cada equipe no seu repositório | Infra mantém `SW-01` apenas para o Gateway e imagens próprias do kit. |
| **SW-02** | `docker-compose.yml` individual por serviço | Cada equipe (individual) | Infra mantém o compose agregador da raiz e o `docker-compose.aws.yml`. |
| **SW-03** | `.env.example` sem segredos reais em cada serviço | Cada equipe no seu repositório | Infra mantém o `.env.example` da raiz do kit. |
| **SW-04** | Aplicação escutar em `0.0.0.0` na porta oficial (8101–8109) | Cada equipe no seu serviço | Infra roteia para essas portas no Gateway (`RFI-04`). |
| **SW-05** | `restart: unless-stopped` no compose individual | Cada equipe (individual) | Infra garante `restart: unless-stopped` no compose agregador e na AWS (`RFI-16`). |
| **SW-07** | Enviar logs a `stdout`/`stderr` em JSON estruturado | Cada equipe no seu serviço | Infra coleta `stdout`/`stderr` via `awslogs`/Promtail (`RNF-29`). |
| **RNF-12** | Serviços stateless (sem sessão em memória/disco) | Equipes de Domínio + Autenticação | Infra garante execução ativo-ativo em `app1` e `app2`. |
| **RNF-13** | Consumidores Kafka em grupo (`group.id` dividindo partições) | Equipes de Domínio | Infra garante 3 partições por tópico (`CT-E09`). |
| **RNF-15** | Serviços não gravam dados de negócio em disco local | Equipes de Domínio | Infra garante ausência de volumes graváveis nos containers de serviço no Compose. |

#### c) Contratos de API REST e Eventos (14 requisitos)

| ID | Requisito (Resumo) | Dono | Fronteira com a Infraestrutura |
|---|---|---|---|
| **CT-A01** | Versionar rotas em `/api/v1/...` | Equipes de Domínio | Infra roteia os prefixos `/api/v1/*` no Gateway (`RFI-04`). |
| **CT-A02** | Convenção uniforme de códigos HTTP | Equipes de Domínio | — |
| **CT-A03** | Modelo de erro RFC 7807 (`application/problem+json`) | Equipes de Domínio | — |
| **CT-A04** | Validação de entrada nas rotas de escrita (`422`) | Equipes de Domínio | — |
| **CT-A05** | Paginação, filtros e ordenação (`size > 100 → 422`) | Equipes de Domínio | — |
| **CT-A06** | Idempotência via `Idempotency-Key` (pedido, lance, frete) | Mercado/Negociação/Pedidos e Logística | — |
| **CT-A08** | Compatibilidade retroativa dentro de `/v1` (`openapi-diff`) | Equipes de Domínio + Teste | — |
| **CT-E01** | Publicar eventos no envelope de 8 campos validado por JSON Schema | Equipes de Domínio (produtoras) | Infra provê o Schema Registry (`18081`). |
| **CT-E02** | Usar `aggregateId` como chave de partição | Equipes de Domínio (produtoras) | — |
| **CT-E03** | Preservar ordem por chave | Equipes de Domínio | Infra provê 3 partições estáveis (`CT-E09`). |
| **CT-E04** | Idempotência no consumidor (`processed_events`) | Equipes de Domínio (consumidoras) | — |
| **CT-E05** | Política de retry (`1s`, `2s`, `4s`) | Equipes de Domínio (consumidoras) | — |
| **CT-E06** | Envio ao Dead Letter Topic (`<servico>.dlt`) | Equipes de Domínio (consumidoras) | Infra cria os tópicos `<servico>.dlt` com retenção 14d (`RNF-43`). |
| **CT-E08** | Propriedade e evolução do contrato de cada evento | Equipe do serviço produtor (Seção 4.3) | Infra apenas consolida o catálogo de referência (`CONTRACTS.md`). |

---

### 3.4 Jurisdição do Grupo de UX/UI + Equipes de Domínio (2 requisitos)

| ID | Requisito (Resumo) | Dono | Fronteira com a Infraestrutura |
|---|---|---|---|
| **RF-13** | Interfaces web para os 7 domínios listando e criando entidades | UX/UI (diretrizes) + Equipes de Domínio (`D-19`) | Infra apenas serve o container `frontends` atrás do Gateway (`RFI-05`). |
| **SW-08** | Construir os front-ends em React + Vite e servi-los por Nginx | UX/UI + Equipes de Domínio | Infra fornece o pipeline de deploy ECR/SSM (`GUIA-DEPLOY-FRONTEND.md`), não o código-fonte React/Vite. |

---

### 3.5 Jurisdição do Grupo de Teste — QA (Medição Independente)

Conforme Seção 4.3 (linhas 161 e 166):
- A **suíte independente de testes**, a **medição oficial de `C`, `C_AWS` e `C_CA`**, o **relatório final de conformidade** (Seções 12 e 13) e a **execução dos testes de carga k6** (`RNF-06`, `RNF-07`, `RNF-09`) são de jurisdição do **Grupo de Teste**.
- A Infraestrutura não declara conformidade nem atribui nota a si mesma (Regra `R11`).

---

## 4. Requisitos Compartilhados (Interface Infraestrutura ↔ Outros Grupos — 18 Requisitos)

Estes requisitos **exigem entrega coordenada** das duas pontas. A tabela define exatamente o limite de responsabilidade da Infraestrutura:

| ID | Requisito | O que a Infraestrutura entrega (nossa jurisdição) | O que o outro grupo precisa entregar |
|---|---|---|---|
| **RF-15** | Rastreio por `correlationId` | Gateway gera/preserva `X-Correlation-Id` na entrada e devolve na resposta. | **Domínios/Auth:** ler, logar em JSON e propagar o ID em chamadas HTTP e eventos Kafka. |
| **RFI-12** | Verificação automatizada | Scripts de validação da infraestrutura (`terraform validate`, health checks, smoke tests de infra). | **Teste (QA):** suíte independente completa (`tests/results/<ID>.json`) e cálculo oficial de `C`/`C_AWS`/`C_CA`. |
| **RNF-05** | Health check profundo `/health/live` e `/health/ready` | Agregador de saúde no Gateway consultando os 9 serviços + RDS + Redpanda e devolvendo `503` ao ALB se houver falha. | **Domínios/Auth:** implementar `GET /health/ready` real em cada API testando PostgreSQL e Redpanda. |
| **RNF-06 / 07 / 09** | Desempenho k6 (GET/POST p95, taxa 5xx ≤ 1%) | Provisionar `t3.large` ativo-ativo, ALB, rede e tuning de Nginx/conexões. | **Teste (QA):** executar k6 (5 min). **Domínios:** otimizar queries e endpoints. |
| **RNF-08** | Propagação de evento p95 ≤ 2 s | Cluster Redpanda saudável com baixa latência. | **Domínios:** produtores/consumidores eficientes sem bloqueio. |
| **RNF-11** | Limite HTTP ≤ 1 MB (413) e evento ≤ 256 KB | Nginx `client_max_body_size 1M;` e tópicos Redpanda com `max.message.bytes=262144`. | **Domínios:** não gerar payloads de evento > 256 KB. |
| **RNF-20** | Criptografia em trânsito (PG + Redpanda TLS/SASL) | RDS com `rds.force_ssl=1`; Redpanda com TLS + SASL/SCRAM-SHA-256 e credenciais no Secrets Manager. | **Banco de Dados:** SSL no PG local. **Domínios/Auth:** clientes PG (`sslmode=require`) e Kafka (`SASL_SSL`/`SCRAM-SHA-256`). |
| **RNF-25** | Rotação de credencial do RDS ≤ 90 dias | Configurar rotação automática no Terraform / Secrets Manager. | **Banco de Dados:** validar compatibilidade operacional das roles/conexões. |
| **RNF-26** | Varredura de imagens (Trivy 0 CRITICAL + ECR `scan_on_push`) | `scan_on_push = true` no ECR (`INF-09`), imagem limpa do Gateway e etapa Trivy no template de CI. | **Domínios/UX:** corrigir vulnerabilidades `CRITICAL` nos próprios `Dockerfile`/dependências. |
| **RNF-28** | Versões fixas de imagens (sem `latest`) | Versões fixas no `docker-compose.yml`, `docker-compose.aws.yml` e Gateway. | **Domínios/UX:** versões fixas em seus `Dockerfile` e `docker-compose.yml`. |
| **RNF-31** | Métricas `/metrics` Prometheus por rota | Scraping automático via ADOT Collector (AWS) e Prometheus (local). | **Domínios/Auth:** expor `GET /metrics` real (`http_requests_total` e `http_request_duration_seconds`). |
| **RNF-32** | Tracing distribuído OpenTelemetry | ADOT Collector → AWS X-Ray (AWS), Jaeger (local) e injeção de `OTEL_*`. | **Domínios/Auth:** instrumentar SDK OTel e propagar `traceparent` no Kafka. |
| **RNF-34** | Métricas e conexões do PostgreSQL | `postgres-exporter` (local), Dashboard RDS + alarme `DatabaseConnections > 80` (AWS). | **Banco de Dados:** análise de uso de conexões e tuning. |
| **RNF-42** | Durabilidade de eventos (`acks=all`, idempotência, `min.insync.replicas=2`, RF=3) | Cluster Redpanda 3 brokers (local e AWS 2+1) + tópicos com `replicas=3` e `min.insync.replicas=2`. | **Domínios/Auth:** configurar produtores com `acks=all` e `enable.idempotence=true`. |
| **CT-A07** | Timeouts (Gateway 30 s; entre serviços 5 s → 504) | Gateway Nginx configurado com timeout de 30 s. | **Domínios/Auth:** timeout de 5 s em chamadas HTTP entre microsserviços. |
| **CT-E07** | Schema Registry com compatibilidade `BACKWARD` | Disponibilizar Schema Registry (`18081`) configurado com política `BACKWARD`. | **Domínios/Auth:** fornecer/registrar o JSON Schema de cada evento que produzem. |

---

## 5. Demarcação nos Critérios Globais de Aceite (`CA-01` a `CA-14`)

| CA | Critério | Jurisdição Primária | Papel da Infraestrutura |
|---|---|---|---|
| **CA-01** | 9 serviços saudáveis em `app1` e `app2` | Infraestrutura + Domínios | Garantir `app1`/`app2` e `/health/ready` profundo; Domínios mantêm serviços saudáveis. |
| **CA-02** | 7 front-ends acessíveis no endereço oficial | Infraestrutura + UX/UI | Rotear os 7 subcaminhos no Gateway; UX/UI entrega os builds/rotas respondendo 200. |
| **CA-03** | Queda de 1 VM não interrompe acesso | **Infraestrutura** | Ativo-ativo + ALB + `/health/ready` profundo + failover ≤ 30 s. |
| **CA-04** | Queda de 1 broker não interrompe produção/consumo | **Infraestrutura** (+ Domínios) | Cluster 3 brokers (2+1 na AWS) + `min.insync.replicas=2`; Domínios usam lista dos 3 brokers. |
| **CA-05** | Tópicos com replicação válida (RF=3, ISR=3) | **Infraestrutura** | `init_topics.sh` + cluster 3 brokers. |
| **CA-06** | Banco restaurado com sucesso a partir de backup | **Banco de Dados** | **Fora da Infra** (Infra apenas habilita backups no RDS via `INF-06`). |
| **CA-07** | Nenhuma credencial versionada (`gitleaks`) | **Todas as Equipes** (cada uma no seu repo) | Infra garante zero achados no `kit-integracao-infraestrutura`. |
| **CA-08** | APIs e ferramentas admin não abertas publicamente | **Infraestrutura** | SGs privados + `127.0.0.1` + SSM port forwarding + login nas ferramentas. |
| **CA-09** | Logs correlacionados entre ≥ 3 serviços | Infraestrutura + Domínios | Infra coleta/centraliza logs e gera `X-Correlation-Id`; Domínios propagam e logam JSON. |
| **CA-10** | Eventos duplicados não geram operações duplicadas | **Equipes de Domínio** | **Fora da Infra** (implementação de `processed_events` e unicidade por `negociacaoId`). |
| **CA-11** | Limites de desempenho k6 atendidos | **Teste + Domínios + Infra** | Infra garante capacidade/rede; Teste executa k6; Domínios otimizam APIs. |
| **CA-12** | Testes de segurança aprovados | Infra + Autenticação + Domínios | Infra responde por `RNF-16` (TLS/301), WAF e Trivy do Gateway; Auth por `RNF-17`/`RNF-18`; todos por `RNF-26`. |
| **CA-13** | Deploy e rollback repetíveis | **Infraestrutura** | Scripts `deploy.sh`, `rolling_update.sh` e CI/CD rolling na AWS. |
| **CA-14** | Queda do primário de banco sem perda em ≤ 60 s | **Banco de Dados** (local) / **Infra** (`INF-06` AWS) | Na AWS, RDS Multi-AZ (`INF-06`); na PoC local, replicação síncrona e `promote_replica.sh` pertencem ao Grupo de BD. |

---

## 6. Escopo Estrito da Equipe de Infraestrutura (Resumo Executivo)

Tudo que a Equipe de Infraestrutura precisa implementar e sustentar para atingir **100% da sua jurisdição**:
- **Rede, Computação, Borda e IaC (`INF-01` a `INF-12`, `RNF-01`, `RNF-14`, `RNF-16`, `RNF-19`, `RNF-22`, `RNF-23`, `RNF-25`, `CT-A07`):** VPC Multi-AZ, SGs, ALB HTTPS/301 + WAF, 2 EC2 `app1`/`app2` ativo-ativo, 1 EC2 `msg`, RDS Multi-AZ + rotação de segredo, SSM sem porta 22, IAM privilégio mínimo, ECR imutável com scan, Budgets 80%, backend S3 remoto, Nginx Gateway com rate limit real por IP e timeout 30s.
- **Health Check Profundo e Failover (`RFI-01` a `RFI-05`, `RNF-02` a `RNF-05`):** agregador `/health/ready` real no Gateway consultando os 9 serviços + DB + Redpanda, retirada em ≤ 15 s e failover ≤ 30 s sem 5xx.
- **Mensageria Redpanda 3 Nós (`RFI-06`, `RFI-07`, `RNF-20`, `RNF-42`, `RNF-43`, `CT-E07`, `CT-E09`):** cluster 3 brokers local e AWS (2+1 com porta Raft `33145`), replicação 3, `min.insync.replicas=2`, retenção 7d/14d, `max.message.bytes=262144`, TLS + SASL/SCRAM-SHA-256 e Schema Registry `BACKWARD`.
- **Operação, Deploy, Segurança de Plataforma e Observabilidade (`RFI-10` a `RFI-16`, `RNF-21`, `RNF-26`, `RNF-28` a `RNF-37`, `RNF-41`):** containers com `restart: unless-stopped` e `healthcheck:`, ferramentas admin com login apenas em `127.0.0.1`/SSM, zero credenciais no repo da Infra (`gitleaks`), Trivy no CI, stack de observabilidade completa local e AWS, scripts `deploy.sh` e `rolling_update.sh`, rolling update AWS (`app1` → `app2`), e runbook/exercício RTO.
