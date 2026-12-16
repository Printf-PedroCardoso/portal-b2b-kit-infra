# Entrega Final — Equipe de Infraestrutura e DevOps (Portal B2B Distribuído)

**Disciplina:** Sistemas Distribuídos — 2026  
**Atividade:** Atividades do Portal B2B (Entrega: 18/12/2026)  
**Equipe:** Grupo 6 — Infraestrutura e DevOps  
**Integrantes:**
- **Pedro Cardoso da Mata**
- **Antoniel Brito Andrade**
- **Flaelisnanda Oliveira dos Santos Dacio**

**Repositório Oficial:** https://github.com/Printf-PedroCardoso/portal-b2b-kit-infra

---

## 1. Conteúdo deste Pacote ZIP

Este pacote foi estruturado para facilitar tanto a **avaliação documental** (relatório técnico, especificação arquitetural e desenhos da arquitetura) quanto a **reprodução simulada completa** da infraestrutura em máquina local (sem necessidade de credenciais ou conta AWS ativa).

```text
infra-portal-b2b/
├── LEIA-ME-ENTREGA.md                          # Este guia rápido de navegação e reprodução
├── RELATORIO-TECNICO-INFRAESTRUTURA.md         # Relatório Técnico completo (Markdown)
├── RELATORIO-TECNICO-INFRAESTRUTURA.html       # Relatório Técnico formatado (abrir no navegador / imprimir PDF)
├── desenhos-arquitetura/                       # Desenhos vetoriais da arquitetura (SVG + HTML + Mermaid)
│   ├── visualizar-diagramas.html               # Visualizador interativo com todos os 4 diagramas
│   ├── 01-arquitetura-aws-infraestrutura.svg   # Topologia física e de rede AWS Multi-AZ
│   ├── 02-arquitetura-local-simulada-poc.svg   # Arquitetura simulada local (40 containers Docker Compose)
│   ├── 03-fluxo-eventos-e-observabilidade.svg  # Cluster Redpanda 2+1 (40 tópicos) + Observabilidade
│   ├── 04-seguranca-e-cicd.svg                 # Segurança Zero Trust (4 camadas) + CI/CD Rolling Update
│   └── diagramas-mermaid.md                    # Fontes Mermaid editáveis (inclui fluxo E2E e runbook DR)
├── README.md                                   # Manual do Kit de Integração
├── CONTRACTS.md                                # Catálogo oficial dos 31 tópicos + 9 DLTs + envelope JSON
├── ORIENTACOES-ARQUITETURA-GRUPOS.md           # Diretrizes arquiteturais unificadas para os 9 grupos
├── checklist_producao.txt                      # Estado real na AWS e checklist de produção/HA
├── Makefile                                    # Atalhos rápidos (`make help`, `make deploy`, `make infra-check`)
├── .env.example                                # Modelo de variáveis locais (sem segredos reais)
├── docker-compose.yml                          # Stack simulada completa (40 containers ativo-ativo)
├── docker-compose.app3.yml                     # Override de escalabilidade horizontal (3ª instância app3)
├── docker-compose.aws.yml                      # Stack de produção/integração nas EC2 AWS
├── docker-compose.admin.aws.yml                # Painéis administrativos via SSM (127.0.0.1)
├── .github/workflows/                          # CI/CD (Gitleaks, Trivy 0 CRITICAL, Rolling Update SSM)
├── docs/                                       # Especificação completa da arquitetura, requisitos, guias e evidência RTO
├── terraform/                                  # IaC AWS completo (11 módulos + envs integracao, hml, prod)
├── gateway/                                    # Gateway Nginx non-root + health-aggregator profundo
├── frontends/                                  # Container front-ends com os 7 subcaminhos de validação
├── database/                                   # Bootstrap PostgreSQL 17.6 local + roles + pg_hba.conf
├── observabilidade/                            # Prometheus, Alertmanager, Grafana, Promtail, ADOT e CW Agent
├── scripts/                                    # 17 scripts locais e AWS (deploy, rolling update, infra-check, RTO)
└── services/                                   # 9 boilerplates FastAPI + biblioteca comum (services/common)
```

---

## 2. Reprodução Simulada Rápida (Passo a Passo para o Avaliador)

**Pré-requisitos:** Docker e Docker Compose v2 (recomendado: 16 GB RAM, 4 vCPU para a stack completa de 40 containers; para testes leves de infraestrutura base, 8 GB RAM são suficientes).

### Etapa 1 — Validação Estática Imediata (sem subir containers)
```bash
cd infra-portal-b2b
bash ./scripts/infra-check.sh
```
Valida formatação e sintaxe Terraform nos 3 ambientes (`integracao`, `hml`, `prod`), ausência de tags `:latest`, ausência de credenciais literais, configuração de rotação RDS ≤ 90 dias, definição integral dos 31 tópicos + 9 DLTs, escala horizontal `app3` e redirecionamentos do Gateway.

### Etapa 2 — Subida Completa da Simulação Local (1 comando)
```bash
cd infra-portal-b2b
./scripts/deploy.sh
# (ou: make deploy)
```
O script automaticamente:
1. Cria `.env` a partir de `.env.example`;
2. Gera a CA e os certificados TLS locais do Redpanda (`./certs/redpanda`);
3. Constrói e sobe os **40 containers** (PostgreSQL 17.6 primário + réplica, Redpanda 3 brokers TLS/SASL, Redis, Gateway Nginx HTTPS, `health-aggregator`, 18 containers de microsserviços em ativo-ativo `app1`+`app2`, 7 front-ends, PgAdmin, Kafka UI, Uptime Kuma, Prometheus, Alertmanager, Grafana, Loki, Promtail, Jaeger e 4 exporters);
4. Inicializa os **31 tópicos oficiais + 9 DLTs** com RF=3, `min.insync.replicas=2` e Schema Registry `BACKWARD`;
5. Aguarda `/health/ready`, `/health/ready/app1` e `/health/ready/app2` retornarem HTTP `200`.

### Etapa 3 — Verificação Automatizada Dinâmica + Testes Manuais
```bash
# Validação automatizada completa (estática + dinâmica na borda, balanceamento, 413, 429, Redpanda TLS/SASL)
bash ./scripts/infra-check.sh

# Testar redirecionamento HTTP -> HTTPS (301) e cabeçalhos de segurança
curl -i http://localhost:8080/health
curl -ki https://localhost:8443/health/ready

# Simular rolling update zero-downtime (app1 -> app2)
./scripts/rolling_update.sh 1.0.1

# Simular queda de um nó (failover ativo-ativo)
docker stop app1-usuarios
curl -k https://localhost:8443/api/v1/usuarios/health   # Continua respondendo via app2
docker start app1-usuarios

# Encerrar e limpar containers/volumes ao final
make down
```

### Etapa 4 — Painéis Locais (acesso exclusivo em `127.0.0.1`)
- **Gateway HTTPS:** `https://localhost:8443` (HTTP `http://localhost:8080` → `301`)
- **Grafana (Dashboard pronto):** `http://127.0.0.1:3000`
- **Prometheus / Alertmanager:** `http://127.0.0.1:9090` / `http://127.0.0.1:9093`
- **Jaeger (Tracing OpenTelemetry):** `http://127.0.0.1:16686`
- **Kafka UI (40 tópicos Redpanda):** `http://127.0.0.1:8090`
- **PgAdmin 4 (pg-primary + pg-replica):** `http://127.0.0.1:5050`
- **Uptime Kuma:** `http://127.0.0.1:3001`

*(Credenciais locais definidas em `.env`, copiadas de `.env.example` na raiz de `infra-portal-b2b/`.)*

---

## 3. Higiene de Segurança do Pacote

Em conformidade com `RFI-14` e `CA-07`, este pacote ZIP contém **zero credenciais reais**, **zero chaves privadas**, **zero arquivos `.env` reais**, **zero `terraform.tfvars` reais** e **zero arquivos `.tfstate`**.
