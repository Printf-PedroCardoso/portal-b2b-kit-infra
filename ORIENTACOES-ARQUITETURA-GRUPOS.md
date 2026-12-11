# GUIA DE DIRETRIZES ARQUITETURAIS E INTEGRAÇÃO — PORTAL B2B DISTRIBUÍDO
**Documento Unificado de Orientações Técnicas para Todas as Equipes**  
**Emissor:** Equipe de Infraestrutura e DevOps  
**Data:** Dezembro de 2026  
**Versão:** 2.1 — Atualizado para PostgreSQL 17 (`BDSD`), 30 Tópicos Redpanda e Deploy AWS

---

## 1. Apresentação e Propósito

Este documento foi elaborado pela **Equipe de Infraestrutura** para alinhar e orientar todos os 9 grupos de trabalho do projeto integrado da disciplina de **Sistemas Distribuídos**.

O **Portal B2B Distribuído** é uma plataforma corporativa baseada em **Microsserviços Orientados a Eventos (*Event-Driven Architecture*)**, projetada para operar em topologia redundante na nuvem da AWS (`us-east-2`) e em ambiente local reprodutível via Docker Compose.

Para que as entregas individuais funcionem de forma harmônica, sem falhas de integração ou acoplamento indevido, **todas as equipes devem seguir rigorosamente as convenções, contratos e diretrizes descritas neste guia**.

---

## 2. Mapa dos Grupos de Trabalho, Atribuições e Repositórios

| Grupo de Trabalho | Integrantes Responsáveis | Serviços / Componentes Atribuídos | Portas Locais | Role DML (PG 17) | Repositório Oficial (GitHub) |
|---|---|---|:---:|:---:|---|
| **1. Autenticação (Equipe A)** | Matheus Alves, Marcos Vinícius Brandão, Vinícius Rodrigues, Ludmila Lima | `usuarios-service` (Identity-Service: Auth, JWT/JWKS, Empresas, RBAC, LGPD) | `8101` | `svc_usuarios` | [`Matheus-Allvz/Identity-Service`](https://github.com/Matheus-Allvz/Identity-Service) |
| **2. Fornecimento e Produtos** | Daniel Coutinho, Davi Alvarenga, Gabriel Vicentte, Rafael Noleto | `produtos-service`, `fornecimentos-service` (Catálogo e Estoque) | `8102`<br>`8103` | `svc_produtos`<br>`svc_fornecimentos` | [`davicalvarenga/Sistema-MicServ-SD`](https://github.com/davicalvarenga/Sistema-MicServ-SD) |
| **3. Compra e Demanda** | Lucca Stuart, Gabriel Martins, Matheus Caetano, Daniel Teixeira, Gabriel Whinter | `demanda-service` (Demandas pontuais e recorrentes) | `8104` | `svc_demanda` | [`LuccaStuart/portal-b2b-compra-demanda`](https://github.com/LuccaStuart/portal-b2b-compra-demanda) |
| **4. Mercado, Negociação e Pedidos** | Brunno Alexcson, Caio Almeida, Daniel Junio Barbosa | `mercado-service` (Matching Engine), `negociacao-service` (Leilões/Venda Direta), `pedidos-service` | `8105`<br>`8106`<br>`8107` | `svc_mercado`<br>`svc_negociacao`<br>`svc_pedidos` | [`brunnoalexcson/portal-b2b-mercado-negociacao-pedidos`](https://github.com/brunnoalexcson/portal-b2b-mercado-negociacao-pedidos) |
| **5. Logística e Transporte** | Gabriel Borges, Pedro Blamires, Gabriel Rodrigues, Heitor Deodato, Jefferson Felex | `logistica-service`, `transportadoras-service` (Cotações, Frota e Despacho) | `8108`<br>`8109` | `svc_logistica`<br>`svc_transportadoras` | [`ArrozbR/portal-b2b-logistica-transporte`](https://github.com/ArrozbR/portal-b2b-logistica-transporte) |
| **6. Banco de Dados** | Rafael Borba, Rafaella Agapito, Leonardo Oliveira, João Pedro Lima, Marcus Vinícius Silva | Modelagem relacional, DDL versionado (`migrations/`), Roles, Trilha de auditoria e Backup/Restore | `5432` | `portal_ddl` / `portal_admin` | [`zzMaverick/BDSD`](https://github.com/zzMaverick/BDSD) |
| **7. UX / UI** | Eduardo Souza Andrade, Hugo Guilherme | Front-end unificado / 7 subcaminhos web e Design System | `80` (container) / Borda | — | [`HugoParzival007/portal-b2b-UI-UX`](https://github.com/HugoParzival007/portal-b2b-UI-UX) |
| **8. Teste e Qualidade** | Amanda Barbosa, Kayky Momoli, Lavínia Moreira, Gabriel Jonas, Matheus Pains, Igor Santos, Nicole Gomes, Igor Balduíno | Suíte independente de testes funcionais, integração, carga (k6) e auditoria | — | — | [`AmandaBfa/AED---Processo-e-Artefato-SD-`](https://github.com/AmandaBfa/AED---Processo-e-Artefato-SD-) |
| **9. Infraestrutura e DevOps** | Pedro Cardoso da Mata, Antoniel Brito Andrade, Flaelisnanda Oliveira Dacio | Gateway Nginx, Nuvem AWS (Terraform), Cluster Redpanda, Redis (denylist), Observabilidade e CI/CD | `8080/8443` (GW)<br>`19092` (Kafka)<br>`6379` (Redis) | Gestão da plataforma | [`Printf-PedroCardoso/portal-b2b-kit-infra`](https://github.com/Printf-PedroCardoso/portal-b2b-kit-infra) |

---

## 3. Visão Geral da Arquitetura do Sistema

O Portal B2B opera sob o princípio de **baixo acoplamento temporal**. Nenhuma API síncrona deve chamar outra API diretamente para fluxos de negócio; todo o avanço do processo de compras, leilões e logística ocorre por emissão e consumo de eventos no cluster Redpanda (compatível com a API do Apache Kafka).

```mermaid
flowchart TB
  subgraph Clientes["Camada de Apresentação (UX/UI)"]
    Browser["Navegador Web (Comprador / Fornecedor / Transportadora / Admin)"]
  end

  subgraph Borda["Camada de Borda e Roteamento"]
    Gateway["Gateway Nginx (Local: 8080->301 / 8443 HTTPS | AWS: ALB + Nginx 8080)\n- TLS 1.2/1.3, Rate Limiting (100 req/s, burst 50) e Limite 1 MB\n- Injeção de X-Correlation-Id e Health Aggregator (/health/ready)\n- Roteamento de APIs (/api/v1/*) e 7 Subcaminhos de Front-ends"]
  end

  subgraph Microsservicos["Microsserviços de Domínio (FastAPI / Stateless)"]
    SvcAuth["usuarios-service\n(:8101)"]
    SvcProd["produtos-service\n(:8102)"]
    SvcForn["fornecimentos-service\n(:8103)"]
    SvcDem["demanda-service\n(:8104)"]
    SvcMerc["mercado-service\n(:8105)"]
    SvcNeg["negociacao-service\n(:8106)"]
    SvcPed["pedidos-service\n(:8107)"]
    SvcLog["logistica-service\n(:8108)"]
    SvcTransp["transportadoras-service\n(:8109)"]
  end

  subgraph Mensageria["Barramento Orientado a Eventos (Cluster Redpanda v24.1.8)"]
    KafkaCluster["3 Brokers Redpanda (rp-0, rp-1, rp-2)\n- Fator de Replicação: 3 | min.insync.replicas = 2\n- TLS + SASL/SCRAM-SHA-256 | Schema Registry BACKWARD (:18081)\n- 30 Tópicos Oficiais + 9 DLTs (ver CONTRACTS.md)"]
  end

  subgraph Persistencia["Camada de Dados (PostgreSQL 17 — Modelo BDSD)"]
    DB[("PostgreSQL 17 (Local: PG 17.6 Primary+Replica | AWS: RDS PG 17)\n- Banco único: portal_b2b\n- Estrutura oficial zzMaverick/BDSD (schema public + migrations/)\n- 9 Roles DML dedicadas: svc_*\n- Pool: máx 5 conexões por réplica")]
  end

  Clientes -->|HTTPS /api/v1/*| Gateway
  Gateway --> SvcAuth
  Gateway --> SvcProd
  Gateway --> SvcForn
  Gateway --> SvcDem
  Gateway --> SvcMerc
  Gateway --> SvcNeg
  Gateway --> SvcPed
  Gateway --> SvcLog
  Gateway --> SvcTransp

  SvcAuth -.->|Publica / Consome Eventos| KafkaCluster
  SvcProd -.->|Publica / Consome Eventos| KafkaCluster
  SvcForn -.->|Publica / Consome Eventos| KafkaCluster
  SvcDem -.->|Publica / Consome Eventos| KafkaCluster
  SvcMerc -.->|Publica / Consome Eventos| KafkaCluster
  SvcNeg -.->|Publica / Consome Eventos| KafkaCluster
  SvcPed -.->|Publica / Consome Eventos| KafkaCluster
  SvcLog -.->|Publica / Consome Eventos| KafkaCluster
  SvcTransp -.->|Publica / Consome Eventos| KafkaCluster

  SvcAuth -->|Role: svc_usuarios| DB
  SvcProd -->|Role: svc_produtos| DB
  SvcForn -->|Role: svc_fornecimentos| DB
  SvcDem -->|Role: svc_demanda| DB
  SvcMerc -->|Role: svc_mercado| DB
  SvcNeg -->|Role: svc_negociacao| DB
  SvcPed -->|Role: svc_pedidos| DB
  SvcLog -->|Role: svc_logistica| DB
  SvcTransp -->|Role: svc_transportadoras| DB
```

---

## 4. Diretrizes Obrigatórias para os Desenvolvedores de Microsserviços

Esta seção aplica-se aos grupos de **Autenticação**, **Fornecimento e Produtos**, **Compra e Demanda**, **Mercado, Negociação e Pedidos** e **Logística e Transporte**.

### 4.1 Padrão de Endpoints REST
- Todas as rotas de negócio devem obrigatoriamente iniciar com o prefixo versionado: `/api/v1/<servico>`.
  - Exemplo: `POST /api/v1/demandas`, `GET /api/v1/produtos`, `POST /api/v1/negociacoes/{id}/lances`.
  - Para o `usuarios-service` (Identity-Service), o Gateway roteia `/api/v1/usuarios`, `/api/v1/auth/`, `/api/v1/tenants`, `/api/v1/users/`, `/api/v1/economic-groups`, `/api/v1/platform/` e `/.well-known/jwks.json`.
- **Nenhum serviço deve expor rotas fora de `/api/v1/`**, exceto endpoints técnicos (`/health`, `/health/live`, `/health/ready`, `/version`, `/metrics`, `/docs`, `/openapi.json` e `/.well-known/jwks.json` no Identity-Service).

### 4.2 Endpoints Técnicos Obrigatórios em TODAS as APIs
1. **`GET /health` e `GET /health/live` (Liveness Probe):** retorna HTTP `200 OK` se o processo estiver vivo (`{"status": "UP"}`).
2. **`GET /health/ready` (Readiness Probe):** testa ativamente conectividade com PostgreSQL e Redpanda; retorna HTTP `200 OK` se saudável ou `503 Service Unavailable` se alguma dependência falhar.
3. **`GET /metrics`:** métricas reais no formato Prometheus (`http_requests_total` e `http_request_duration_seconds` — consulte [`docs/GUIA-OBSERVABILIDADE-GRUPOS.md`](docs/GUIA-OBSERVABILIDADE-GRUPOS.md)).
4. **`GET /docs` e `GET /openapi.json`:** documentação Swagger/OpenAPI habilitada.

### 4.3 Padrão Obrigatório de Resposta de Erro (RFC 7807)
Todas as respostas de erro HTTP (4xx e 5xx) devem utilizar **RFC 7807 (Problem Details)** com `Content-Type: application/problem+json`:
```json
{
  "type": "https://portal-b2b.corp/erros/estoque-insuficiente",
  "title": "Estoque Insuficiente",
  "status": 422,
  "detail": "A quantidade solicitada (101) excede o estoque atual disponível (70).",
  "instance": "/api/v1/fornecimentos/f-123/estoque",
  "correlationId": "d3b07384-d113-4f9e-8c65-27a36c8d76e4",
  "timestamp": "2026-12-03T10:15:30Z"
}
```

### 4.4 Cabeçalho de Rastreabilidade (`X-Correlation-Id`) e OpenTelemetry
- O Gateway Nginx gera ou encaminha o cabeçalho HTTP `X-Correlation-Id`.
- Extraia esse cabeçalho na requisição, devolva-o na resposta, inclua-o em **todos os logs JSON** e propague-o no campo `correlationId` dos eventos Kafka.
- Para tracing distribuído (AWS X-Ray / Jaeger), siga [`docs/GUIA-OBSERVABILIDADE-GRUPOS.md`](docs/GUIA-OBSERVABILIDADE-GRUPOS.md) propagando o header W3C `traceparent`.

### 4.5 Padrão de Logs Estruturados
Nunca utilize `print()`. Emita JSON linha a linha para `stdout` (sem senhas, tokens ou dados sensíveis — `RNF-27`):
```json
{"timestamp": "2026-12-03T10:20:00Z", "level": "INFO", "service": "pedidos-service", "correlationId": "d3b07384...", "message": "Pedido criado com sucesso", "pedido_id": "ped-9988"}
```

### 4.6 Paginação e Limites
- Todas as rotas de listagem (`GET`) devem implementar paginação (`?page=1&size=10`), rejeitando `size > 100` com **HTTP 422**.
- O Gateway impõe limite de corpo HTTP de **1 MB** (acima retorna **413**) e timeout de **30 s** (chamadas entre serviços devem respeitar **5 s**).

---

## 5. Diretrizes para o Grupo de Banco de Dados ([`zzMaverick/BDSD`](https://github.com/zzMaverick/BDSD))

A Equipe de Infraestrutura provisiona o **PostgreSQL 17.6** no ambiente local (`pg-primary` + `pg-replica`) e o **Amazon RDS PostgreSQL 17** na AWS, integrando-o de forma autônoma ao repositório oficial [`zzMaverick/BDSD`](https://github.com/zzMaverick/BDSD) (conforme [`docs/GUIA-DEPLOY-BANCO.md`](docs/GUIA-DEPLOY-BANCO.md)).

### 5.1 Modelo de Banco Atual (PostgreSQL 17 + `zzMaverick/BDSD`)
- **Banco lógico único:** `portal_b2b`.
- **Estrutura oficial vigente (`database/init/` local e `migrations/` no `BDSD`):**
  - Baseline composto por `01_estrutura.sql` (**13 tabelas no schema `public`** conforme contrato `DR-BD-002`) e `02_carga_perfis.sql` (perfis `COMPRADOR`, `FORNECEDOR`, `TRANSPORTADORA`).
  - Novas tabelas, alterações de colunas ou schemas específicos de domínio entram como **migrations incrementais numeradas** em `migrations/` no repositório [`zzMaverick/BDSD`](https://github.com/zzMaverick/BDSD), validadas em CI (`postgres:17.6-alpine`) e aplicadas automaticamente no RDS com registro de checksum `SHA-256` em `public.schema_migrations`.
  - *(Nota de desvio formal)*: o projeto original previa 9 schemas isolados no script `database/01-init.legacy.sql` (não mais montado). Na arquitetura vigente de integração, a modelagem física oficial segue o `zzMaverick/BDSD` no schema `public` (mais eventuais schemas/migrations aprovados pelo Grupo de BD).

> [!IMPORTANT]
> **Isolamento Lógico Obrigatório entre Domínios:**  
> Mesmo compartilhando o banco `portal_b2b` e o schema `public` do `BDSD`, nenhum microsserviço deve consultar ou alterar diretamente tabelas que não pertencem ao seu domínio. Toda integração entre domínios deve ocorrer via **eventos Redpanda** ou API REST pública.

### 5.2 Gerenciamento de Usuários e Permissões (Roles)
1. **`portal_admin`:** usuário administrativo geral da infraestrutura (nunca injetado no `.env` dos containers de aplicação; segregado em `.env.admin` na AWS).
2. **`portal_ddl`:** role de migrações estruturais no RDS (criada por `scripts/aws-init-rds.sh`).
3. **`svc_<nome>` (9 roles: `svc_usuarios` a `svc_transportadoras`):**
   - Credencial DML exclusiva de cada microsserviço (`SELECT`, `INSERT`, `UPDATE`, `DELETE` + `USAGE, SELECT` em sequences, reaplicadas automaticamente via `database/permissions/01_roles_e_permissoes.sql` após cada migration).
   - Sem privilégios de `SUPERUSER`, `CREATEDB`, `CREATEROLE` ou `REPLICATION`.

### 5.3 Controle Estrito do Pool de Conexões
- O limite recomendado da instância RDS `db.t4g.medium` é de **100 conexões simultâneas**.
- Com 9 microsserviços em 2 instâncias ativo-ativo (`app1` e `app2`), **cada microsserviço deve configurar seu pool para no máximo 5 conexões (`DB_POOL_MAX=5`)**:
  $$\text{Total Máximo} = 18 \text{ réplicas} \times 5 \text{ conexões} = 90 \text{ conexões} \le 100$$

### 5.4 Trilha de Auditoria Imutável
Operações sensíveis devem gravar registros append-only (`audit_log`), com bloqueio DDL de `UPDATE` e `DELETE` para roles de runtime (`RNF-24`).

---

## 6. Diretrizes para Mensageria e Eventos (Redpanda / Kafka)

O barramento oficial é o **Cluster Redpanda v24.1.8** (3 brokers, fator de replicação 3, `min.insync.replicas=2`, retenção 7 dias, DLTs 14 dias, payload máximo 256 KB, Schema Registry em modo `BACKWARD` na porta `18081`).

> [!IMPORTANT]
> **Fonte única da verdade:** o catálogo detalhado de produtores, consumidores e chaves dos **30 tópicos oficiais + 9 DLTs** está em [**`CONTRACTS.md`**](CONTRACTS.md).

### 6.1 Resumo dos 30 Tópicos Oficiais + 9 DLTs

| Grupo de Tópicos | Quantidade | Tópicos |
|---|:---:|---|
| **Negócio (CT-E09)** | 15 | `empresa_cadastrada`, `produto_cadastrado`, `fornecimento_criado`, `estoque_atualizado`, `demanda_criada`, `demanda_recorrente_gerada`, `modo_negociacao_definido`, `leilao_iniciado`, `lance_realizado`, `negociacao_fechada`, `pedido_criado`, `pedido_atualizado`, `solicitacao_frete_criada`, `cotacao_recebida`, `frete_selecionado` |
| **Governança / Estado — Identity (issues #2, #10 e #15)** | 5 | `tenant_bloqueado`, `usuario_bloqueado`, `sessao_comprometida`, `usuario_cadastrado`, `empresa_atualizada` *(compactado)* |
| **Logística e Transporte (issue #5)** | 4 | `rastreio_atualizado`, `entrega_concluida`, `frete_indisponivel`, `relogio_ajustado` |
| **Fornecimento e Produtos (issue #8)** | 4 | `produto_atualizado`, `produto_excluido`, `fornecimento_atualizado`, `reserva_estoque_recusada` |
| **Compra, Demanda e Mercado (issue #9)** | 1 | `demanda_cancelada` |
| **Negociação e Pedidos (issue #3)** | 1 | `pedido_temporario_solicitado` |
| **Dead Letter Topics (CT-E06)** | 9 | `usuarios.dlt`, `produtos.dlt`, `fornecimentos.dlt`, `demanda.dlt`, `mercado.dlt`, `negociacao.dlt`, `pedidos.dlt`, `logistica.dlt`, `transportadoras.dlt` |

### 6.2 Envelope Canônico Obrigatório de Mensagem (CT-E01)
Todos os eventos devem seguir rigorosamente os **8 campos** do envelope (atenção ao nome exato **`eventVersion`**):

```json
{
  "eventId": "a8098c1a-f86e-11da-bd1a-00112444be1e",
  "eventType": "pedido_criado",
  "eventVersion": "1.0",
  "timestamp": "2026-12-03T10:30:00.000Z",
  "source": "pedidos-service",
  "correlationId": "d3b07384-d113-4f9e-8c65-27a36c8d76e4",
  "aggregateId": "ped-998811",
  "payload": {
    "pedidoId": "ped-998811",
    "negociacaoId": "neg-7788",
    "compradorId": "comp-12",
    "fornecedorId": "forn-34",
    "produtoId": "prod-1",
    "quantidade": 100.0,
    "valorTotal": 5000.00,
    "status": "CRIADO"
  }
}
```

### 6.3 Regras de Ouro da Mensageria
1. **Chave de Partição (`Key`):** passe sempre o `aggregateId` da entidade (ver coluna "Chave de Partição" em [`CONTRACTS.md`](CONTRACTS.md)) para garantir ordenação por entidade.
2. **Idempotência no Consumo (`CT-E04`):** verifique se o `eventId` já foi processado antes de aplicar efeitos colaterais (tabela `processed_events`).
3. **Retry e DLT (`CT-E05`, `CT-E06`):** 3 tentativas com backoff exponencial (`1s`, `2s`, `4s`); após esgotar, publique em `<seu-servico>.dlt`.
4. **Durabilidade e Segurança (`RNF-20`, `RNF-42`):** configure produtores com `acks=all`, `enable.idempotence=true` e suporte às variáveis de ambiente `KAFKA_BOOTSTRAP_SERVERS`, `KAFKA_SECURITY_PROTOCOL`, `KAFKA_SASL_MECHANISM`, `KAFKA_SASL_USERNAME`, `KAFKA_SASL_PASSWORD` e `KAFKA_SSL_CAFILE`.

---

## 7. Diretrizes para o Grupo de Autenticação ([`Matheus-Allvz/Identity-Service`](https://github.com/Matheus-Allvz/Identity-Service))

### 7.1 Formato e Assinatura do Token JWT
- Autenticação stateless via **JWT (RFC 7519)** com access token de **15 minutos** e refresh token de **8 horas**, apoiada por denylist no **Redis** (`6379`) para logout imediato.
- O Identity-Service expõe `/.well-known/jwks.json` (RS256) atrás do Gateway; os demais serviços devem validar o token conforme o contrato acordado com a Equipe A (e, nos ambientes que ainda usarem fallback simétrico do kit, ler `JWT_ALGORITHM` e `JWT_SECRET_KEY` via ambiente).

### 7.2 Controle de Acesso (RBAC) e LGPD
- Validar perfis (`comprador`, `fornecedor`, `transportadora`, `admin`), recusando chamadas indevidas com **HTTP 403**.
- Expor anonimização LGPD (`POST /api/v1/usuarios/{id}/anonimizar`) substituindo dados pessoais por identificadores irreversíveis, preservando integridade referencial.

---

## 8. Diretrizes para o Grupo de Logística e Transporte ([`ArrozbR/portal-b2b-logistica-transporte`](https://github.com/ArrozbR/portal-b2b-logistica-transporte))

1. `logistica-service` consome `pedido_criado` e publica `solicitacao_frete_criada`.
2. `transportadoras-service` publica cotações (`cotacao_recebida`) das transportadoras homologadas.
3. **Critério de Seleção:** menor preço de frete; desempate por menor prazo de entrega em dias úteis.
4. Ao selecionar a vencedora, publica `frete_selecionado` (ou `frete_indisponivel` se não houver oferta viável), além de `rastreio_atualizado`, `entrega_concluida` e `relogio_ajustado` conforme [`CONTRACTS.md`](CONTRACTS.md).

---

## 9. Diretrizes para o Grupo de UX/UI ([`HugoParzival007/portal-b2b-UI-UX`](https://github.com/HugoParzival007/portal-b2b-UI-UX))

### 9.1 Ponto de Entrada e Roteamento
- Todas as chamadas às APIs devem usar **caminhos relativos** (`/api/v1/...`) apontando para o **Gateway oficial** (`https://localhost:8443/api/v1/...` localmente ou `https://<ALB_DNS>/api/v1/...` na AWS). **Nunca aponte diretamente para as portas internas `8101`–`8109`.**
- O Gateway Nginx na AWS encaminha `/` e todas as rotas não-API ao container `frontends:80` (ver [`docs/GUIA-DEPLOY-FRONTEND.md`](docs/GUIA-DEPLOY-FRONTEND.md)).

### 9.2 Subcaminhos Oficiais dos 7 Front-ends (RFI-05)
Os 7 subcaminhos configurados no Gateway (`gateway/common_routes.conf`, `gateway/nginx.aws.conf` e `frontends/nginx.conf`, com redirect `301` automático sem barra final) são:
- `/usuarios/` — Autenticação, Empresas e Usuários
- `/produtos/` — Catálogo de Produtos
- `/fornecimentos/` — Ofertas de Fornecimento e Estoque
- `/demanda/` — Demandas de Compra
- `/negociacao/` — Mercado, Matching e Sala de Leilões/Negociações
- `/pedidos/` — Painel de Pedidos e Histórico
- `/logistica/` — Solicitações de Frete, Cotações, Frota e Rastreio

### 9.3 Tratamento Visual de Erros
- Ao receber erros RFC 7807 (4xx/5xx), exiba `title` e `detail` de forma clara ao usuário e apresente o `correlationId` para rastreabilidade de suporte.

---

## 10. Diretrizes para o Grupo de Teste e Qualidade ([`AmandaBfa/AED---Processo-e-Artefato-SD-`](https://github.com/AmandaBfa/AED---Processo-e-Artefato-SD-))

O **Grupo de Teste** audita de forma **independente** todos os entregáveis, a conformidade dos requisitos e os testes de carga k6 (conforme demarcação em [`docs/JURISDICAO-INFRA-E-DEMARCACAO-REQUISITOS.md`](docs/JURISDICAO-INFRA-E-DEMARCACAO-REQUISITOS.md)).

### Metas de Qualidade e SLAs (Seção 8 dos Requisitos)
1. **Latência de Leitura (p95):** ≤ **500 ms** (`50 req/s` PoC / `100 req/s` AWS, referência de 200 usuários simultâneos).
2. **Latência de Escrita (p95):** ≤ **1000 ms** (`15 req/s` PoC / `30 req/s` AWS).
3. **Taxa de Erro HTTP 5xx:** ≤ **1%** sob carga.
4. **Idempotência Real:** reentrega do mesmo evento ou `Idempotency-Key` não pode duplicar registros.
5. **Segregação RBAC:** perfis não autorizados devem receber **HTTP 403**.

---

## 11. Como Utilizar o Kit de Integração e Publicar na AWS

### 11.1 Inicialização Local (Ambiente Docker Compose)
```bash
# 1. Criar .env local (configure as senhas no arquivo; nunca versione no Git)
make env

# 2. Subir infraestrutura base (gera certs TLS do Redpanda, sobe PG 17, Redpanda 3x, Redis, Gateway, Health Aggregator e UIs, e cria os 30 tópicos + 9 DLTs)
make infra-up

# Ou subir a stack completa com os boilerplates (app1 + app2) e observabilidade:
make up
```

### 11.2 URLs Locais Disponíveis
- **Gateway Oficial (HTTPS):** `https://localhost:8443` (`http://localhost:8080` retorna `301 → HTTPS`; `/health`, `/health/live`, `/health/ready` e `/version` respondem em ambas).
- **PostgreSQL 17.6:** `127.0.0.1:5432` (`pg-primary`) e `127.0.0.1:5433` (`pg-replica`) — banco `portal_b2b`, credenciais no seu `.env`.
- **PgAdmin 4:** `http://127.0.0.1:5050` — login definido por `PGADMIN_DEFAULT_EMAIL` / `PGADMIN_DEFAULT_PASSWORD` no `.env` (`pg-primary` e `pg-replica` já pré-cadastrados).
- **Kafka UI:** `http://127.0.0.1:8090` — login definido por `KAFKA_UI_USER` / `KAFKA_UI_PASSWORD` no `.env` (monitora os **30 tópicos + 9 DLTs**).
- **Cluster Redpanda (TLS + SASL/SCRAM-SHA-256):** `127.0.0.1:19092` (CA em `./certs/redpanda/ca.crt`, usuário/senha no `.env`) e Schema Registry em `http://127.0.0.1:18081`.
- **Redis (Denylist Identity):** `127.0.0.1:6379`.
- **Observabilidade (`make up`):** Grafana (`127.0.0.1:3000`), Prometheus (`127.0.0.1:9090`), Alertmanager (`127.0.0.1:9093`), Loki (`127.0.0.1:3100`), Jaeger (`127.0.0.1:16686`) e Uptime Kuma (`127.0.0.1:3001`).

### 11.3 Deploy Automático na AWS (GitHub Actions)
- **Microsserviços:** siga [`docs/GUIA-DEPLOY-GRUPOS.md`](docs/GUIA-DEPLOY-GRUPOS.md) + template [`docs/templates/deploy-microservico.yml`](docs/templates/deploy-microservico.yml) (Build → Trivy 0 CRITICAL → ECR → Rolling Update SSM `app1 → app2`).
- **Front-end unificado:** siga [`docs/GUIA-DEPLOY-FRONTEND.md`](docs/GUIA-DEPLOY-FRONTEND.md).
- **Banco de Dados (`BDSD`):** siga [`docs/GUIA-DEPLOY-BANCO.md`](docs/GUIA-DEPLOY-BANCO.md) + template [`docs/templates/deploy-banco-bdsd.yml`](docs/templates/deploy-banco-bdsd.yml).
- **Observabilidade (CloudWatch + X-Ray):** siga [`docs/GUIA-OBSERVABILIDADE-GRUPOS.md`](docs/GUIA-OBSERVABILIDADE-GRUPOS.md).

---

## 12. Canais de Contato e Suporte da Infraestrutura

- **Pedro Cardoso da Mata**
- **Antoniel Brito Andrade**
- **Flaelisnanda Oliveira dos Santos Dacio**

---
*Equipe de Infraestrutura e DevOps — Sistemas Distribuídos 2026*  
*Documento de Diretrizes e Alinhamento Arquitetural — Portal B2B Distribuído*
