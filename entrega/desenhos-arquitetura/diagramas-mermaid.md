# Diagramas de Arquitetura (Código-Fonte Mermaid) — Portal B2B Distribuído

**Equipe de Infraestrutura e DevOps:** Pedro Cardoso da Mata, Antoniel Brito Andrade, Flaelisnanda Oliveira dos Santos Dacio  
**Disciplina:** Sistemas Distribuídos — 2026  

> **Nota:** As versões vetoriais prontas para visualização sem dependências externas estão nos arquivos `.svg` desta mesma pasta e podem ser abertas em conjunto pelo arquivo [`visualizar-diagramas.html`](visualizar-diagramas.html).

---

## 1. Infraestrutura AWS (Visão Física e de Rede Multi-AZ)

```mermaid
flowchart TB
  subgraph Internet["Internet Pública"]
    Client["Clientes B2B (Web / API)"]
  end

  subgraph AWS["AWS Cloud (Região us-east-2 — Ohio)"]
    DNS["DNS Público (portal-b2b.printf-pedro.com.br) + ACM TLS 1.2/1.3\n(Route 53 opcional em modules/alb)"]
    WAF["AWS WAFv2 (CommonRuleSet + KnownBadInputs)"]

    subgraph VPC["VPC 10.0.0.0/16 (portal-b2b-vpc)"]
      subgraph PublicSubnets["Sub-redes Públicas (2 AZs)"]
        subgraph SubnetPubA["Subnet Pública 1 (us-east-2a) — 10.0.1.0/24"]
          ALB_A["ALB Nó A (80->301->443)"]
          NAT_A["NAT Gateway + EIP (PA-01)"]
        end
        subgraph SubnetPubB["Subnet Pública 2 (us-east-2b) — 10.0.2.0/24"]
          ALB_B["ALB Nó B (80->301->443)"]
        end
      end

      IGW["Internet Gateway"]
      IGW <--> PublicSubnets
      NAT_A <--> IGW

      subgraph PrivateAppSubnets["Sub-redes Privadas de Aplicação (app_sg — sem SSH :22)"]
        subgraph SubnetAppA["Subnet Privada App 1 (us-east-2a) — 10.0.10.0/24"]
          EC2_APP1["EC2 app1 (t3.large, gp3 50 GB KMS)\n- Gateway Nginx (:8080, non-root)\n- health-aggregator (:8089, STRICT)\n- 9 Microsserviços (:8101..:8109)\n- Container frontends (:80)\n- Redpanda rp-0 (:19092 / Raft :33145)\n- ADOT Collector + CW Agent + Admin UIs (127.0.0.1)"]
        end
        subgraph SubnetAppB["Subnet Privada App 2 (us-east-2b) — 10.0.11.0/24"]
          EC2_APP2["EC2 app2 (t3.large, gp3 50 GB KMS)\n- Gateway Nginx (:8080, non-root)\n- health-aggregator (:8089, STRICT)\n- 9 Microsserviços (:8101..:8109)\n- Container frontends (:80)\n- Redpanda rp-1 (:19092 / Raft :33145)\n- ADOT Collector + CW Agent"]
        end
      end

      subgraph PrivateMsgSubnet["Sub-rede Privada de Mensageria (msg_sg)"]
        subgraph SubnetMsgA["Subnet Privada Msg (us-east-2a) — 10.0.20.0/24"]
          EC2_MSG["EC2 mensageria (t3.large, gp3 50 GB KMS)\n- Redpanda rp-2 (:19092 TLS/SASL, Raft :33145)\n- Schema Registry (:18081 — BACKWARD)\n- Redis 7.4.6 (:6379 — Denylist JWT)\n- Timer ConsumerLag -> CloudWatch"]
        end
      end

      subgraph PrivateDBSubnets["Sub-redes Privadas de Banco de Dados (rds_sg)"]
        subgraph SubnetDbA["Subnet DB 1 (us-east-2a) — 10.0.30.0/24"]
          RDS_PRI[("RDS PostgreSQL 17 Primário\ndb.t4g.medium | gp3 50-200 GB KMS\nrds.force_ssl=1 | Backup 7d + PITR")]
        end
        subgraph SubnetDbB["Subnet DB 2 (us-east-2b) — 10.0.31.0/24"]
          RDS_STB[("RDS PostgreSQL 17 Standby Multi-AZ\nReplicação síncrona | Failover 30-60s")]
        end
      end
    end

    subgraph Managed["Serviços Gerenciados & Governança"]
      SM["AWS Secrets Manager (5 segredos + rotação RDS <= 90d)"]
      SSM["AWS SSM Session Manager (Zero SSH)"]
      ECR["Amazon ECR (18 repos IMMUTABLE + scan_on_push)"]
      CW["CloudWatch Logs (30d KMS) + X-Ray + SNS"]
      BUDGET["AWS Budgets (US$ 500 / alerta 80%) + EventBridge Scheduler"]
    end
  end

  Client --> DNS --> WAF --> ALB_A & ALB_B
  ALB_A & ALB_B -->|HTTP :8080 /health/ready| EC2_APP1 & EC2_APP2
  EC2_APP1 <-->|Kafka :19092 / Raft :33145| EC2_APP2
  EC2_APP1 & EC2_APP2 <-->|Kafka :19092 / Raft :33145 / SR :18081 / Redis :6379| EC2_MSG
  EC2_APP1 & EC2_APP2 -->|TCP :5432 TLS| RDS_PRI
  RDS_PRI -.->|Replicação Síncrona Multi-AZ| RDS_STB
  EC2_APP1 & EC2_APP2 & EC2_MSG -.->|IAM Instance Profile (IMDSv2 hop=2)| SM & ECR & CW & SSM
```

---

## 2. Fluxo Ponta a Ponta Orientado a Eventos (Core B2B)

```mermaid
sequenceDiagram
  autonumber
  actor Fornecedor
  actor Comprador
  actor Transp as Transportadora
  participant GW as ALB / Gateway Nginx
  participant Fornec as fornecimentos-service
  participant Demanda as demanda-service
  participant RP as Redpanda 2+1 (31 tópicos)
  participant Mercado as mercado-service
  participant Negoc as negociacao-service
  participant Pedidos as pedidos-service
  participant Logist as logistica-service
  participant TranspSvc as transportadoras-service

  Fornecedor->>GW: POST /api/v1/fornecimentos
  GW->>Fornec: Roteamento + X-Correlation-Id
  Fornec->>RP: Publica fornecimento_criado e estoque_atualizado

  Comprador->>GW: POST /api/v1/demandas
  GW->>Demanda: Roteamento + X-Correlation-Id
  Demanda->>RP: Publica demanda_criada

  RP-->>Mercado: Consome fornecimento_criado & demanda_criada
  Mercado->>RP: Publica modo_negociacao_definido / leilao_iniciado

  RP-->>Negoc: Consome eventos do Matching Engine
  Comprador->>GW: POST /api/v1/negociacoes/{id}/lances
  GW->>Negoc: Valida lance
  Negoc->>RP: Publica lance_realizado -> negociacao_fechada

  RP-->>Pedidos: Consome negociacao_fechada (idempotente)
  Pedidos->>RP: Publica pedido_criado

  RP-->>Logist: Consome pedido_criado
  Logist->>RP: Publica solicitacao_frete_criada
  RP-->>TranspSvc: Consome solicitacao_frete_criada
  Transp->>GW: POST /api/v1/transportadoras/cotacoes
  TranspSvc->>RP: Publica cotacao_recebida
  RP-->>Logist: Seleciona melhor frete
  Logist->>RP: Publica frete_selecionado
  RP-->>Pedidos: Atualiza status -> FRETE_SELECIONADO
  Pedidos->>RP: Publica pedido_atualizado
```

---

## 3. Pipeline de Observabilidade Unificada (AWS e Local)

```mermaid
flowchart LR
  subgraph Sources["Fontes (9 APIs + Gateway + Redpanda + RDS)"]
    Logs["Logs JSON (stdout/stderr)\nX-Correlation-Id"]
    Metrics["Métricas /metrics (Prometheus)\n+ ConsumerLag + RDS + Host"]
    Traces["Traces OpenTelemetry\nOTLP :4318 + traceparent"]
  end

  subgraph AWSObs["AWS (Produção / Integração)"]
    CWLogs["CloudWatch Logs (4 Groups, KMS, 30d)"]
    ADOT["ADOT Collector v0.40.1 + CW Agent"]
    CWDash["CloudWatch Dashboard (12 widgets) + EMF"]
    XRay["AWS X-Ray"]
    SNS["3 Alarmes CloudWatch -> Amazon SNS"]
  end

  subgraph LocalObs["Local (PoC Docker Compose)"]
    Promtail["Promtail -> Loki (:3100)"]
    Prom["Prometheus (:9090) + 4 Exporters"]
    Grafana["Grafana (:3000) + Alertmanager (:9093)"]
    Jaeger["Jaeger (:16686)"]
  end

  Logs --> CWLogs
  Logs --> Promtail
  Metrics --> ADOT --> CWDash --> SNS
  Metrics --> Prom --> Grafana
  Traces --> ADOT --> XRay
  Traces --> Jaeger
```

---

## 4. Runbook de Recuperação de Desastres — Ordem Estrita (RTO ≤ 60 min)

```mermaid
flowchart TD
  T0["T0: Declaração do Incidente (Líder de Infraestrutura)"] --> T1["T1: Rede, Segurança, Segredos e KMS\nterraform apply (network, security, secrets, observability)"]
  T1 --> T2["T2: Restauração do RDS PostgreSQL 17 Multi-AZ\nPITR / Snapshot + validação roles/schemas (BDSD)"]
  T2 --> T3["T3: Cluster Redpanda 2+1 + Redis\nQuórum 3 nós + 31 tópicos + 9 DLTs + BACKWARD"]
  T3 --> T4["T4: Aplicações (app1 e app2)\naws-sync-env.sh + migrations + docker-compose.aws.yml"]
  T4 --> T5["T5: Validação da Borda ALB /health/ready == 200\nComprovação real em hml: 51,60 min <= 60 min (APROVADO)"]
```
