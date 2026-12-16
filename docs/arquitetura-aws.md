# 01. ARQUITETURA DE REFERÊNCIA AWS — PORTAL B2B DISTRIBUÍDO
**Versão:** 1.1  
**Data:** 2026-12-10  
**Status:** Aprovado para Implementação e Validação  
**Ambiente Alvo:** AWS (`us-east-2` — Ohio, conforme restrição de SCP da conta AWS; mesma tabela de preços de `us-east-1`)  
**Autor:** Arquiteto(a) de Nuvem Sênior (AWS / DevOps / Sistemas Distribuídos)

---

## 1. Visão Geral do Sistema

O **Portal B2B Distribuído** é uma plataforma corporativa projetada para conectar empresas compradoras, fornecedoras e transportadoras em um ecossistema desacoplado, resiliente e orientado a eventos (*event-driven*). A solução orquestra a publicação de demandas de compra, ofertas de fornecimento com controle de estoque, processamento de correspondência (*matching engine*), negociações comerciais automatizadas (via venda direta, leilão direto ou leilão reverso), consolidação de pedidos de compra e cotação/contratação logística com transportadoras homologadas.

### 1.1 Objetivos Arquiteturais
- **Desacoplamento e Assincronismo:** Comunicação inter-serviços baseada em eventos Kafka através do cluster Redpanda, eliminando acoplamento temporal e chamadas síncronas em cascata.
- **Alta Disponibilidade e Resiliência:** Arquitetura ativa-ativa com distribuição em múltiplas Zonas de Disponibilidade (Multi-AZ) na AWS, suportando falhas isoladas de instâncias de aplicação, nós de mensageria ou banco de dados sem indisponibilidade de serviço.
- **Segurança em Profundidade:** Ausência total de acesso administrativo direto via SSH (porta 22 bloqueada), isolamento estrito de rede em sub-redes privadas, segregação de banco por roles DML de privilégio mínimo (`svc_*`) com isolamento lógico por domínio, inspeção WAF na borda e gestão centralizada de segredos via AWS Secrets Manager.
- **Eficiência Financeira:** Conformidade estrita com o teto orçamentário mensal de US$ 500 para ambientes ativos em `us-east-2` (mesma tabela de preços de `us-east-1`).

### 1.2 Atores e Domínios do Sistema
O sistema atende quatro perfis de usuários humanos e um ator de processamento autônomo:
1. **Comprador:** Registra demandas de compra pontuais ou recorrentes e participa de leilões e negociações diretas.
2. **Fornecedor:** Cadastra produtos, publica ofertas de fornecimento, monitora estoque e envia lances/propostas.
3. **Transportadora:** Consulta solicitações de frete geradas a partir de pedidos confirmados e submete cotações logísticas competitivas (preço e prazo).
4. **Administrador:** Gerencia empresas, acessos, parâmetros de plataforma e auditoria operacional.
5. **Matching Engine (Processo Interno):** Motor reativo hospedado no `mercado-service` que consome eventos de oferta e demanda, cruzando requisitos de produtos, quantidades e preços para disparar negociações.

---

## 2. Diagramas de Arquitetura

### 2.1 Diagrama de Infraestrutura AWS (Visão Física e de Rede)

A topologia de rede provisionada na região `us-east-2` (Ohio) utiliza uma Virtual Private Cloud (VPC) dedicada subdividida em sub-redes públicas e privadas distribuídas estrategicamente entre duas Zonas de Disponibilidade derivadas dinamicamente da região (`us-east-2a` e `us-east-2b`).

```mermaid
flowchart TB
  subgraph Internet["Internet Pública"]
    Client["Clientes B2B (Web / API)"]
  end

  subgraph AWS["AWS Cloud (Região us-east-2)"]
    WAF["AWS WAF (Regras Gerenciadas)"]
    DNS["DNS Público Externo (portal-b2b.printf-pedro.com.br -> ALB)\n(Route 53 opcional em modules/alb)"]

    subgraph VPC["VPC 10.0.0.0/16 (portal-b2b-vpc)"]
      
      subgraph PublicSubnets["Sub-redes Públicas (Ingresso e Saída)"]
        subgraph SubnetPubA["Subnet Pública 1 (us-east-2a) - 10.0.1.0/24"]
          ALB_A["ALB Nó A (Portas 80/443)"]
          NAT_A["NAT Gateway A"]
        end
        subgraph SubnetPubB["Subnet Pública 2 (us-east-2b) - 10.0.2.0/24"]
          ALB_B["ALB Nó B (Portas 80/443)"]
        end
      end

      IGW["Internet Gateway"]
      IGW <--> PublicSubnets
      NAT_A <--> IGW

      subgraph PrivateAppSubnets["Sub-redes Privadas de Aplicação"]
        subgraph SubnetAppA["Subnet Privada App 1 (us-east-2a) - 10.0.10.0/24"]
          EC2_APP1["EC2 app1 (t3.large)\n- Nginx Reverse Gateway (8080)\n- 9 Microsserviços (8101-8109)\n- Container Front-ends (80)\n- Redpanda Broker rp-0 (19092)"]
        end

        subgraph SubnetAppB["Subnet Privada App 2 (us-east-2b) - 10.0.11.0/24"]
          EC2_APP2["EC2 app2 (t3.large)\n- Nginx Reverse Gateway (8080)\n- 9 Microsserviços (8101-8109)\n- Container Front-ends (80)\n- Redpanda Broker rp-1 (19092)"]
        end
      end

      subgraph PrivateMsgSubnet["Sub-rede Privada de Mensageria"]
        subgraph SubnetMsgA["Subnet Privada Msg (us-east-2a) - 10.0.20.0/24"]
          EC2_MSG["EC2 mensageria (t3.large)\n- Redpanda Broker rp-2 (19092)\n- Schema Registry Embutido (18081)\n- Redis Denylist (6379)"]
        end
      end

      subgraph PrivateDBSubnets["Sub-redes Privadas de Banco de Dados"]
        subgraph SubnetDbA["Subnet DB 1 (us-east-2a) - 10.0.30.0/24"]
          RDS_PRI[("RDS PostgreSQL 17 (Primário)\n- Read/Write (portal_b2b | Modelagem: BDSD)\n- 9 Roles DML Isoladas (svc_*)\n- Storage gp3 Criptografado")]
        end
        subgraph SubnetDbB["Subnet DB 2 (us-east-2b) - 10.0.31.0/24"]
          RDS_STB[("RDS PostgreSQL 17 (Standby Multi-AZ)\n- Replicação Síncrona Física\n- Failover Automático")]
        end
      end

    end

    subgraph AWS_Services["Serviços Gerenciados e Governança"]
      SM["AWS Secrets Manager\n(Credenciais e Chaves JWT)"]
      CW["Amazon CloudWatch\n(Logs, Métricas, Alarmes)"]
      ECR["Amazon ECR\n(Imagens Imutáveis)"]
      SSM["AWS Systems Manager\n(Session Manager / Acesso Seguro)"]
      BUDGET["AWS Budgets\n(Alerta a 80% de US$ 500)"]
    end
  end

  %% Conexões de Entrada e Borda
  Client --> DNS
  DNS --> WAF
  WAF --> ALB_A
  WAF --> ALB_B

  %% Roteamento do ALB para Instâncias
  ALB_A -->|HTTP 8080: /health/ready| EC2_APP1
  ALB_A -->|HTTP 8080: /health/ready| EC2_APP2
  ALB_B -->|HTTP 8080: /health/ready| EC2_APP1
  ALB_B -->|HTTP 8080: /health/ready| EC2_APP2

  %% Quórum do Redpanda
  EC2_APP1 <-->|Raft / Kafka 19092| EC2_APP2
  EC2_APP1 <-->|Raft / Kafka 19092 + Redis 6379| EC2_MSG
  EC2_APP2 <-->|Raft / Kafka 19092 + Redis 6379| EC2_MSG

  %% Conexão ao Banco de Dados
  EC2_APP1 -->|Porta 5432 - TLS| RDS_PRI
  EC2_APP2 -->|Porta 5432 - TLS| RDS_PRI
  RDS_PRI -.->|Replicação Síncrona Multi-AZ| RDS_STB

  %% Integrações de Gestão e Segurança
  EC2_APP1 -.->|IAM Instance Profile| SM
  EC2_APP2 -.->|IAM Instance Profile| SM
  EC2_MSG -.->|IAM Instance Profile| SM
  EC2_APP1 -.->|Envio de Logs/Métricas| CW
  EC2_APP2 -.->|Envio de Logs/Métricas| CW
  EC2_MSG -.->|Envio de Logs/Métricas| CW
  EC2_APP1 -.->|Acesso via SSM| SSM
  EC2_APP2 -.->|Acesso via SSM| SSM
  EC2_MSG -.->|Acesso via SSM| SSM
```

### 2.2 Diagrama de Fluxo de Negócio e Eventos Ponta a Ponta

O fluxo ilustra o ciclo de vida completo de uma transação B2B, cobrindo os passos 1 a 10 da Seção 2 do documento de requisitos.

```mermaid
sequenceDiagram
  autonumber
  actor Fornecedor as Fornecedor
  actor Comprador as Comprador
  actor Transp as Transportadora
  participant Gateway as ALB / Gateway Nginx
  participant UsuariosSvc as usuarios-service
  participant ProdutosSvc as produtos-service
  participant FornecSvc as fornecimentos-service
  participant DemandaSvc as demanda-service
  participant Redpanda as Redpanda Cluster
  participant MercadoSvc as mercado-service
  participant NegocSvc as negociacao-service
  participant PedidosSvc as pedidos-service
  participant LogistSvc as logistica-service
  participant TranspSvc as transportadoras-service

  Note over Fornecedor, Transp: Passo 0: Homologação e Catálogo
  Fornecedor->>Gateway: POST /api/v1/fornecimentos (Fornecimento + Estoque)
  Gateway->>FornecSvc: Roteamento /api/v1/fornecimentos
  FornecSvc->>Redpanda: Publica "fornecimento_criado" e "estoque_atualizado"

  Comprador->>Gateway: POST /api/v1/demandas (Demanda de Compra)
  Gateway->>DemandaSvc: Roteamento /api/v1/demandas
  DemandaSvc->>Redpanda: Publica "demanda_criada"

  Note over Redpanda, MercadoSvc: Passo 1-4: Matching Engine
  Redpanda-->>MercadoSvc: Consome "fornecimento_criado" e "demanda_criada"
  MercadoSvc->>MercadoSvc: Avalia compatibilidade (Produto, Qtd, Preço Teto)
  MercadoSvc->>Redpanda: Publica "modo_negociacao_definido" (e "leilao_iniciado" se aplicável)

  Note over Redpanda, NegocSvc: Passo 5-6: Negociação e Lances
  Redpanda-->>NegocSvc: Consome "modo_negociacao_definido" / "leilao_iniciado"
  Comprador->>Gateway: POST /api/v1/negociacoes/{id}/lances
  Gateway->>NegocSvc: Valida lance superior
  NegocSvc->>Redpanda: Publica "lance_realizado"
  NegocSvc->>NegocSvc: Conclui leilão / negociação
  NegocSvc->>Redpanda: Publica "negociacao_fechada"

  Note over Redpanda, PedidosSvc: Passo 7: Emissão do Pedido
  Redpanda-->>PedidosSvc: Consome "negociacao_fechada" (Idempotência via negociacaoId)
  PedidosSvc->>PedidosSvc: Cria Pedido (Status: CRIADO)
  PedidosSvc->>Redpanda: Publica "pedido_criado"

  Note over Redpanda, LogistSvc: Passo 8-10: Cotação Logística e Despacho
  Redpanda-->>LogistSvc: Consome "pedido_criado"
  LogistSvc->>LogistSvc: Cria Solicitação de Frete (Pedido -> AGUARDANDO_FRETE)
  LogistSvc->>Redpanda: Publica "solicitacao_frete_criada"
  
  Redpanda-->>TranspSvc: Consome "solicitacao_frete_criada"
  TranspSvc->>Redpanda: Publica cotações "cotacao_recebida" (Transportadoras homologadas)
  
  Redpanda-->>LogistSvc: Consome "cotacao_recebida" (Avalia menor preço / prazo)
  LogistSvc->>LogistSvc: Seleciona cotação vencedora
  LogistSvc->>Redpanda: Publica "frete_selecionado"

  Redpanda-->>PedidosSvc: Consome "frete_selecionado"
  PedidosSvc->>PedidosSvc: Atualiza Pedido -> FRETE_SELECIONADO
  PedidosSvc->>Redpanda: Publica "pedido_atualizado"
```

---

## 3. Decisões de Arquitetura (ADRs)

### ADR-01: Runtime de Execução — Docker Compose em EC2 vs. Kubernetes (EKS) / ECS
- **Status:** Aprovado (Conforme RES-06, D-05)
- **Contexto:** A especificação exige hospedar 9 microsserviços, o container de front-ends (7 subcaminhos), gateways locais e 1 broker Redpanda por VM, dentro do orçamento estrito de US$ 500/mês (RES-03).
- **Alternativas Consideradas:**
  1. *Amazon EKS:* Custo fixo do control plane (~US$ 73/mês) mais overhead de nodes gerenciados e complexidade de operadores Kafka/Redpanda excederiam o orçamento e a capacidade de 16 GB/4 vCPU do ambiente de desenvolvimento.
  2. *Amazon ECS com Fargate:* Custo elevado por vCPU/hora ao manter 14 containers por EC2 (`28` nas 2 AZs + mensageria) ativos ininterruptamente em 2 AZs (estimado em > US$ 400 apenas em computação Fargate).
  3. *Docker Compose em EC2 Ubuntu 22.04 LTS:* Menor custo fixo, paridade total entre ambiente local e AWS, orquestração declarativa simples e compatibilidade nativa com a infraestrutura documentada.
- **Decisão:** Adotar Docker Compose plugin em instâncias EC2 Ubuntu 22.04 LTS.
- **Consequências:** Requer scripts dedicados para orquestração de deploy, health checking e rolling updates (`scripts/rolling_update.sh`).

### ADR-02: Cluster de Mensageria — Redpanda Autogerenciado vs. Amazon MSK
- **Status:** Aprovado (Conforme RES-07)
- **Contexto:** A plataforma demanda mensageria de alta vazão compatível com a API Apache Kafka, além de Schema Registry integrado.
- **Alternativas Consideradas:**
  1. *Amazon MSK (Managed Streaming for Kafka):* Custo mínimo inicial de cluster MSK com 3 brokers (instâncias `kafka.t3.small` ou `m5.large`) ultrapassa US$ 250 a US$ 350/mês, inviabilizando o orçamento total de US$ 500.
  2. *Apache Kafka tradicional em EC2:* Demanda JVM pesada, Apache ZooKeeper ou KRaft com alto consumo de memória RAM por instância.
  3. *Redpanda em C++:* Motor ultrarrápido sem JVM, suporte nativo a Raft, compatibilidade 100% com Kafka API e Schema Registry embutido na porta 18081 sem custos de licenciamento.
- **Decisão:** Provisionar cluster Redpanda com 3 brokers em topologia distribuída.

### ADR-03: Topologia do Cluster Redpanda (2+1)
- **Status:** Aprovado (Conforme seção 4.2 e D-17)
- **Contexto:** Para garantir durabilidade com fator de replicação 3 (`min.insync.replicas=2`, RNF-42), são necessários 3 brokers distintos.
- **Alternativas Consideradas:**
  1. *3 instâncias EC2 exclusivas para mensageria:* Aumentaria o custo de computação em mais 2 instâncias `t3.large` (~US$ 120/mês a mais).
  2. *Topologia Híbrida 2+1:* Broker `rp-0` co-hospedado na `app1`, broker `rp-1` na `app2`, e broker `rp-2` em uma terceira EC2 dedicada em sub-rede isolada.
- **Decisão:** Implementar a topologia 2+1. As instâncias `app1` e `app2` executam um broker cada, enquanto uma EC2 `compute_msg` dedicada executa o terceiro broker, fechando o quórum Raft e suportando a queda de qualquer nó individual sem perda de ISR.

### ADR-04: Banco de Dados — RDS Multi-AZ PostgreSQL 17 vs. Instância EC2 Própria
- **Status:** Aprovado e Atualizado para PG 17 (Conforme RES-08, INF-06, D-02 e paridade com `zzMaverick/BDSD`)
- **Contexto:** Necessidade de replicação síncrona física entre Zonas de Disponibilidade, RPO ≤ 5 min (RNF-38), RTO ≤ 60 min (RNF-37), backups automáticos e paridade com o PostgreSQL 17 adotado pela equipe de Banco de Dados.
- **Alternativas Consideradas:**
  1. *PostgreSQL autogerenciado em EC2 com Patroni/streaming:* Exigiria complexidade operacional adicional, configuração manual de testemunha e manutenção de rotinas de backup.
  2. *Amazon Aurora PostgreSQL:* Custo por I/O e instância mínima mais elevado.
  3. *Amazon RDS PostgreSQL 17 Multi-AZ:* Provisionamento gerenciado com 1 nó primário e 1 nó standby síncrono em AZs distintas, failover automático transparente (comutação de DNS em ~30-60 s), point-in-time recovery nativo e zero perda de dados confirmados.
- **Decisão:** Adotar RDS PostgreSQL 17 Multi-AZ (`db.t4g.medium`, `engine_version = "17"`, parameter group `postgres17` com `rds.force_ssl = 1`), com `multi_az = true` ativo nos 3 ambientes (`integracao`, `hml` e `prod`).

### ADR-05: Banco Lógico Único e Governança Delegada ao Grupo de BD (`zzMaverick/BDSD`)
- **Status:** Aprovado e Atualizado (Conforme D-02, RFI-08, RFI-09.1 a RFI-09.3 e integração com [`zzMaverick/BDSD`](https://github.com/zzMaverick/BDSD))
- **Contexto:** Garantir autonomia total da modelagem ao Grupo de Banco de Dados (`zzMaverick/BDSD`) sem ultrapassar os limites de conexões (RNF-10) e mantendo custos previsíveis.
- **Decisão:** A Infraestrutura provê um único banco lógico `portal_b2b` no RDS PostgreSQL 17, TLS obrigatório (`rds.force_ssl = 1`), segregação de roles (`portal_admin` em `.env.admin`, `portal_ddl` para migrações e as 9 roles DML `svc_*` sem privilégios DDL em runtime) e a esteira automatizada de migrations via SSM. Toda a definição de schemas, tabelas, políticas RLS, trilha de auditoria e evoluções em `migrations/` é de jurisdição exclusiva do Grupo de Banco de Dados em [`zzMaverick/BDSD`](https://github.com/zzMaverick/BDSD).

### ADR-06: Roteamento de Borda — Application Load Balancer (ALB) + Nginx Reverso Local
- **Status:** Aprovado (Conforme RFI-01, INF-03, D-04)
- **Contexto:** Oferecer endereço único HTTPS na porta 443, distribuir carga em ativo-ativo (RFI-02), realizar terminação TLS gerenciada e rotear tráfego para os 9 serviços e 7 front-ends.
- **Decisão:** O ALB atua como ponto de entrada público gerenciado, direcionando as requisições para o gateway Nginx local nas portas 8080 das EC2 privadas. O Nginx interno efetua o roteamento por prefixo (`/api/v1/*` para portas 8101-8109 e `/*` para os front-ends), injetando os cabeçalhos de rastreamento (`X-Correlation-Id`, `X-Served-By`).

### ADR-07: Acesso Administrativo Sem Bastion Host — AWS SSM Session Manager
- **Status:** Aprovado (Conforme INF-02, INF-07, RNF-21)
- **Contexto:** Eliminar a superfície de ataque de instâncias públicas e portas SSH abertas na internet.
- **Decisão:** Bloquear categoricamente a porta 22 em todos os Security Groups. O acesso shell e o encaminhamento de portas (*port forwarding*) para ferramentas administrativas (PgAdmin na 5050, Kafka UI na 8090 e Uptime Kuma na 3001) é realizado unicamente via AWS Systems Manager Session Manager autenticado via IAM/AWS CLI.

### ADR-08: Redis Compartilhado na EC2 `compute_msg` — Denylist de Tokens (Identity-Service)
- **Status:** Aprovado (Demanda da Equipe A / Issue #2, conforme RES-03, RES-06, INF-02, RNF-04)
- **Contexto:** O `usuarios-service` (Identity-Service) passou a utilizar Redis (`redis:7.4.6-alpine`, `maxmemory 256mb`, AOF) para manter a denylist de revogação imediata de tokens no logout. Como a camada de aplicação roda em ativo-ativo (`app1` e `app2`), o Redis precisa ser compartilhado entre as duas instâncias para evitar inconsistência de estado (logout no `app1` não invalidando token no `app2`).
- **Alternativas Avaliadas:**
  1. *Redis local em `app1`:* Violaria o RNF-04 (derrubar `app1` no teste de caos indisponibilizaria o Redis para a `app2`).
  2. *Amazon ElastiCache gerenciado:* Acrescentaria custo mensal recorrente por ambiente, pressionando o teto orçamentário de US$ 500 (RES-03).
  3. *Container Redis na EC2 `compute_msg`:* Custo adicional zero, aproveita a folga da `t3.large` de mensageria, mantém a independência das quedas de `app1`/`app2` e isola o acesso via regra explícita na porta `6379` no `msg_sg` apenas para `app_sg`, com senha gerenciada no AWS Secrets Manager (`portal-b2b/<ambiente>/redis`).
- **Decisão:** Executar o container Redis compartilhado na EC2 `compute_msg` (`rp-2`). Trade-off aceito e documentado (análogo à PA-01): indisponibilidade total da VM `compute_msg` afeta a consulta à denylist até a restauração da instância, com impacto mitigado pelo TTL curto dos access tokens (15 min — RNF-17).

---

## 4. Mapeamento de Requisitos para Recursos AWS

A tabela abaixo estabelece o mapeamento rastreável entre os identificadores do documento de requisitos e os recursos concretos da AWS declarados no Terraform.

| ID Requisito | Tipo de Requisito | Recurso AWS Concreto | Módulo Terraform | Descrição / Configuração Implementada |
|---|---|---|---|---|
| **INF-01** | Rede e Topologia | `aws_vpc`, `aws_subnet`, `aws_route_table`, `aws_nat_gateway`, `aws_eip` | `modules/network` | VPC 10.0.0.0/16 com **7 subnets** (2 públicas + 5 privadas: 2 App, 1 Msg, 2 DB) distribuídas em 2 AZs dinâmicas (`us-east-2a`, `us-east-2b`). |
| **INF-02** | Segurança de Rede | `aws_security_group`, `aws_security_group_rule` | `modules/security` | SGs específicos (`alb_sg`, `app_sg`, `msg_sg`, `rds_sg`, incluindo porta Raft `33145` e Redis `6379`). Nenhuma porta 22 aberta. RDS só aceita tráfego da `app_sg`. |
| **INF-03** | Balanceamento e Borda | `aws_lb`, `aws_lb_listener`, `aws_lb_target_group`, `aws_route53_record` | `modules/alb` | ALB com listener 443 (certificado ACM), redirecionamento 80->443, health check profundo em `/health/ready` (via `health-aggregator`) e DNS Route 53 opcional. |
| **INF-04** | Computação Aplicação | `aws_instance` (2x), `aws_ebs_volume` | `modules/compute_app` | 2 instâncias `t3.large` em subnets privadas de AZs distintas, gp3 50 GB criptografado por KMS, registradas no Target Group. |
| **INF-05** | Computação Mensageria | `aws_instance` (1x), `aws_ebs_volume` | `modules/compute_msg` | 1 instância `t3.large` em subnet privada, gp3 50 GB criptografado, dedicada ao broker `rp-2` e Redis (`6379`) com SG `msg_sg`. |
| **INF-06** | Banco de Dados Relacional | `aws_db_instance`, `aws_db_subnet_group`, `aws_db_parameter_group` | `modules/rds` | **PostgreSQL 17** (`postgres17`, `rds.force_ssl=1`), Multi-AZ (`integracao`, `hml` e `prod`), `publicly_accessible = false`, `storage_encrypted = true`, backup 7 dias, auto-scaling 50–200 GB. |
| **INF-07** | Acesso Administrativo | `aws_iam_role_policy_attachment` (`AmazonSSMManagedInstanceCore`) | `modules/security` | Instâncias EC2 sem `key_name` SSH; canal administrativo exclusivo via SSM Session Manager. |
| **INF-08** | Privilégio Mínimo IAM | `aws_iam_policy`, `aws_iam_role`, `aws_iam_instance_profile`, `aws_iam_user` | `modules/security` (`main.tf`, `ci_cd.tf`) | Permissão estrita para EC2 (Secrets Manager, CloudWatch, X-Ray, ECR pull) e usuário `ci-deployer` para GitHub Actions (ECR push + SSM/EC2/RDS). |
| **INF-09** | Registro de Containers | `aws_ecr_repository` | `modules/ecr` | 18 repositórios ECR com `image_tag_mutability = "IMMUTABLE"`, `scan_on_push = true` e lifecycle de 30 imagens. |
| **INF-10** | Controle Orçamentário | `aws_budgets_budget`, `aws_scheduler_schedule` | `modules/budgets`, `modules/scheduler` | Alerta automático a 80% real / 100% forecast de US$ 500 + EventBridge Scheduler em `integracao` (stop 00:00 / start 09:50–09:58 BRT). |
| **INF-11** | Parametrização IaC | Estrutura de diretórios `envs/` com `backend` S3 e DynamoDB | `envs/*` | Ambientes `integracao`, `hml` e `prod` isolados com tags padrão obrigatórias (`Projeto`, `Ambiente`, `Responsavel`). |
| **INF-12** | Automação de Bootstrap | `user_data` script (cloud-init) | `modules/compute_*` | Instalação automatizada do Docker, Docker Compose, AWS CLI, `chrony` (NTP), `psql` e `unattended-upgrades`. |
| **RNF-01** | Disponibilidade Geral | AWS Multi-AZ + ALB Target Group | `modules/alb`, `modules/compute_app`, `modules/rds` | Garantia de redundância em todas as camadas para meta ≥ 99,5% mensal. |
| **RNF-16** | Criptografia na Borda | `aws_acm_certificate`, `aws_lb_listener` | `modules/alb` | Listener HTTPS com TLS 1.2/1.3 e redirecionamento forçado da porta HTTP 80. |
| **RNF-19** | Gestão de Segredos | `aws_secretsmanager_secret`, `aws_secretsmanager_secret_version` | `modules/secrets` | Armazenamento de credenciais do banco, chaves privadas JWT e senhas de serviço; lidos em runtime via IAM. |
| **RNF-22** | Proteção de Borda (WAF) | `aws_wafv2_web_acl`, `aws_wafv2_web_acl_association` | `modules/alb` | WAF com regras gerenciadas `AWSManagedRulesCommonRuleSet` e `AWSManagedRulesKnownBadInputsRuleSet`. |
| **RNF-25** | Rotação de Credenciais | `aws_secretsmanager_secret_rotation` | `modules/secrets` | Integração com Lambda para rotação de senhas do PostgreSQL em prazo ≤ 90 dias. |
| **RNF-32** | Tracing Distribuído | AWS X-Ray Daemon / OpenTelemetry Collector | `modules/observability` | Rastreamento distribuído de ponta a ponta com injeção de Trace ID. |
| **RNF-36** | Retenção de Logs | `aws_cloudwatch_log_group` | `modules/observability` | Log groups criptografados com retenção exata de 30 dias. |
| **RNF-37** | Tempo de Recuperação (RTO) | Procedimento e automação de rebuild | Documentação de Runbook | Meta RTO ≤ 60 minutos comprovada via Terraform plan/apply e scripts de bootstrap. |
| **RNF-38** | Ponto de Recuperação (RPO) | `aws_db_instance` Point-in-Time Recovery | `modules/rds` | Backup contínuo de logs de transação com RPO ≤ 5 minutos. |

---

## 5. Arquitetura de Segurança em Profundidade

### 5.1 Isolamento de Rede e Regras de Security Group
A estratégia de segurança de rede adota a política de "zero confiança" (*zero trust*) interna:
- **Camada Pública (ALB):** O `alb_sg` aceita exclusivamente tráfego de entrada nas portas 80 e 443 originado da internet (`0.0.0.0/0`), com saída liberada para comunicação com o target group interno na porta 8080 (`app_sg`).
- **Camada de Aplicação (`app_sg`):** Não possui endereço IP público. O tráfego de entrada na porta 8080 é restrito à origem do `alb_sg`. Comunicação inter-broker e Schema Registry nas portas explícitas `19092`, `18081` e Raft `33145` é permitida exclusivamente entre `app_sg` e `msg_sg`. Tráfego de saída é liberado via NAT Gateway para serviços AWS e atualizações de pacotes.
- **Camada de Mensageria (`msg_sg`):** Aceita conexões nas portas `19092` (Kafka/Redpanda), `18081` (Schema Registry), `33145` (Raft RPC do cluster 2+1) e `6379` (Redis compartilhado para denylist do Identity-Service) unicamente originadas do `app_sg`.
- **Camada de Dados (`rds_sg`):** Bloqueia categoricamente qualquer conexão externa. Aceita conexões na porta 5432 unicamente originadas das instâncias com o `app_sg`.
- **Eliminação da Porta 22:** Nenhuma regra de Security Group autoriza a porta 22 (SSH). Todo o gerenciamento de instâncias ocorre por túnel TLS via AWS Systems Manager.

### 5.2 Identidade e Controle de Acesso (IAM)
- Cada instância EC2 recebe um *IAM Instance Profile* com privilégios estritamente delimitados:
  - Leitura pontual de segredos no AWS Secrets Manager sob o caminho `portal-b2b/<ambiente>/*`.
  - Download de imagens no Amazon ECR sob a política `ecr:GetDownloadUrlForLayer`, `ecr:BatchGetImage`, `ecr:BatchCheckLayerAvailability`.
  - Envio de logs e métricas para o CloudWatch Logs e CloudWatch Metrics.
  - Associação à política gerenciada `AmazonSSMManagedInstanceCore`.
- Nenhuma chave de acesso estática (`AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`) é gravada em disco, arquivos de configuração ou variáveis de ambiente.

### 5.3 Criptografia em Repouso e em Trânsito
- **Em Repouso:** Volumes EBS raiz e de dados utilizam criptografia `gp3` gerenciada por chave AWS KMS. A instância RDS PostgreSQL utiliza criptografia de armazenamento via KMS. Os Log Groups do CloudWatch possuem criptografia KMS ativada com *key policy* explícita autorizando o serviço `logs.<região>.amazonaws.com`.
- **Em Trânsito:** O tráfego externo cliente-ALB utiliza TLS 1.2 ou 1.3 obrigatório com cipher suites seguras. A comunicação das aplicações com o RDS exige `sslmode=require` (`rds.force_ssl = 1`). O tráfego entre brokers Redpanda e clientes Kafka utiliza TLS e `SASL/SCRAM-SHA-256` na PoC local e nos clusters AWS 2+1 configurados via `scripts/aws-setup-redpanda-cluster.sh` (ativo em `integracao`).

### 5.4 Proteção de Ferramentas Administrativas
Ferramentas de suporte operacional (PgAdmin, Kafka UI, Uptime Kuma) são configuradas nos nós EC2 para escuta restrita em `127.0.0.1` (loopback), protegidas por senhas fortes. O acesso de desenvolvedores e DBAs é efetuado através de encaminhamento de portas criptografado via AWS CLI:
```bash
aws ssm start-session --target <instance-id> \
  --document-name AWS-StartPortForwardingSession \
  --parameters '{"portNumber":["5050"],"localPortNumber":["5050"]}'
```

### 5.5 Conformidade com a LGPD (Lei Geral de Proteção de Dados)
- **Minimização de Dados:** Apenas nome e e-mail corporativo de usuários são armazenados nas tabelas do domínio de usuários (`usuarios-service`).
- **Sanitização de Logs:** Filtros no formatador JSON de logs suprimem senhas, tokens de autorização e e-mails de clientes.
- **Anonimização:** O `usuarios-service` implementa o endpoint `POST /api/v1/usuarios/{id}/anonimizar`, que substitui dados pessoais por identificadores irreconhecíveis (*hash* irreversível), preservando a consistência transacional do histórico de compras.
- **Tratamento Geográfico:** Em ambiente de homologação/PoC na região `us-east-2` (Ohio), utilizam-se dados puramente sintéticos (conforme D-08).

---

## 6. Arquitetura de Observabilidade e Monitoramento

A solução implementa o pilar de observabilidade unificado em métricas, logs e traces distribuídos.

```mermaid
flowchart LR
  subgraph Apps["Instâncias de Aplicação (app1 / app2)"]
    FastAPI["9 Microsserviços FastAPI\n(/metrics, Logs JSON, OTel)"]
    Nginx["Gateway Nginx Local\n(Logs de Acesso com X-Correlation-Id)"]
  end

  subgraph RedpandaBroker["Cluster Redpanda (rp-0, rp-1, rp-2)"]
    RP_Metrics["Métricas Prometheus\n(Lag, ISR, Partições)"]
  end

  subgraph RDS_Inst["RDS PostgreSQL 17 Multi-AZ"]
    RDS_Metrics["Métricas de Conexões e Réplica"]
  end

  subgraph CloudWatchUnified["Amazon CloudWatch & X-Ray"]
    CW_Agent["CloudWatch Agent + Sidecar ADOT\n(Métricas EC2 / Prometheus EMF / OTLP)"]
    CW_Logs["CloudWatch Logs Group\n(Retenção: 30 dias criptografados)"]
    CW_Alarms["CloudWatch Alarms\n- UnHealthyHostCount >= 1\n- ConsumerLag > 1000\n- DatabaseConnections > 80"]
    XRay["AWS X-Ray\n(Rastreamento Distribuído)"]
    SNS["Amazon SNS\n(Notificação por E-mail)"]
  end

  FastAPI -->|Logs Estruturados JSON| CW_Logs
  Nginx -->|Logs de Acesso| CW_Logs
  FastAPI -->|OTel Spans| XRay
  FastAPI -->|Métricas de Aplicação| CW_Agent
  RP_Metrics --> CW_Agent
  RDS_Metrics --> CW_Agent
  CW_Agent --> CW_Alarms
  CW_Alarms --> SNS
```

### 6.1 Logs Centralizados
- **Formato Padronizado:** Todos os serviços emitem logs estruturados em JSON para `stdout`/`stderr`:
  ```json
  {
    "timestamp": "2026-10-22T20:15:00.123Z",
    "level": "INFO",
    "service": "pedidos-service",
    "correlationId": "c3b8a6e1-8842-4b2a-bf32-6cf7b7c53d10",
    "message": "Pedido criado com sucesso",
    "aggregateId": "ped-99812"
  }
  ```
- **Rastreamento por Correlation ID:** O cabeçalho `X-Correlation-Id` é validado ou gerado na camada de borda pelo Nginx e propagado por todos os microsserviços através de chamadas HTTP e no campo `correlationId` do envelope JSON de eventos Kafka (enquanto o contexto W3C `traceparent` é propagado como cabeçalho Kafka).
- **Retenção:** 30 dias obrigatórios em AWS CloudWatch Log Groups com KMS (RNF-36).

### 6.2 Métricas e Alarmes Críticos
1. **Saúde de Instância e Falhas:** O Target Group do ALB detecta instância indisponível em ≤ 15 s (intervalo 5 s × 3 falhas consecutivas em `/health/ready`) e aciona o failover automático; o alarme CloudWatch `UnHealthyHostCount >= 1` (período de 60 s) notifica a equipe via SNS.
2. **Consumer Lag do Redpanda:** Monitoramento da defasagem de consumo por grupo (`consumer_lag`). Alarme configurado para `lag > 1000` por mais de 2 minutos (RNF-33).
3. **Conexões PostgreSQL:** Alarme disparado se conexões ativas excederem 80 (limite operacional de 90 conexões com pool de 5 por serviço, RNF-10).
4. **Alerta de Custo:** Alarme do AWS Budgets configurado para disparar notificação com 80% do teto mensal (US$ 400).

---

## 7. Estratégia de Continuidade, Resiliência e Runbook de Recuperação

### 7.1 Metas de Recuperação (RTO / RPO)
- **RTO (Recovery Time Objective):** ≤ 60 minutos (RNF-37).
- **RPO (Recovery Point Objective):** ≤ 5 minutos (RNF-38).

### 7.2 Matriz de Tolerância a Falhas

| Componente Afetado | Comportamento do Sistema | Ação Automática | Ação Manual / Runbook |
|---|---|---|---|
| **Queda da EC2 `app1`** | `app2` absorve 100% do tráfego sem erro 5xx. Broker `rp-1` e `rp-2` mantêm quórum Raft (2 de 3). | O ALB detecta falha em ≤ 15 s e remove `app1` do Target Group. | Provisionar nova EC2 via Terraform e reanexar ao cluster. |
| **Queda do Broker `rp-2`** | `rp-0` e `rp-1` continuam atendendo com ISR = 2 e `min.insync.replicas = 2`. Zero eventos perdidos. | O cluster Redpanda reelege líderes de partição em < 2 s. | Reiniciar container ou restaurar a EC2 `compute_msg`. |
| **Queda do Primário RDS** | Escrita suspensa momentaneamente durante a promoção do nó secundário. | O RDS detecta a falha e promove automaticamente o nó standby na AZ oposta (~30-60 s). O CNAME DNS do RDS é atualizado. | Nenhuma ação manual no banco; validar restabelecimento do pool de conexões das APIs. |

### 7.3 Runbook Detalhado de Recuperação de Desastres (DR)

Em caso de colapso estrutural do ambiente, a restauração segue a **ordem estrita de precedência:**
$$\text{Rede} \longrightarrow \text{RDS PostgreSQL} \longrightarrow \text{Redpanda Cluster} \longrightarrow \text{Aplicações (app1/app2)} \longrightarrow \text{ALB / Gateway}$$

```mermaid
flowchart TD
  Step1["1. Declaração do Incidente\n(Líder de Infraestrutura assume o comando)"] --> Step2["2. Restauração da Rede (VPC, Subnets, SGs, Rotas)\n`terraform apply -target=module.network`"]
  Step2 --> Step3["3. Restauração do RDS Multi-AZ\nPoint-in-Time Recovery ou Snapshot Recente\nValidação de Schemas e Roles"]
  Step3 --> Step4["4. Restauração do Cluster Redpanda e Redis\nSubida dos 3 brokers (rp-0, rp-1, rp-2) e Redis\nCriação dos 31 tópicos + 9 DLTs e validação do ISR=3"]
  Step4 --> Step5["5. Deploy das Instâncias de Aplicação\nExecução dos Jobs de Migração (portal_ddl)\nSubida dos 9 microsserviços e container frontends"]
  Step5 --> Step6["6. Habilitação do ALB e Verificação de Borda\nChecagem profunda /health/ready\nValidação do DNS público oficial"]
  Step6 --> Step7["7. Encerramento do Incidente e Post-Mortem\nEmissão de relatório técnico"]
```

#### Procedimento Passo a Passo:
1. **Declaração do Incidente:** O líder da Equipe de Infraestrutura declara formalmente o incidente crítico, abrindo sala de comando e registrando o timestamp inicial ($T_0$).
2. **Reconstrução da Infraestrutura Base:**
   ```bash
   cd terraform/envs/prod
   terraform init
   terraform apply -target=module.network -target=module.security -target=module.secrets -auto-approve
   ```
3. **Restauração e Verificação do Banco de Dados:**
   - Se o RDS original estiver corrompido, executar a restauração a partir do último snapshot ou Point-in-Time Recovery (passando o Security Group do RDS para permitir acesso das EC2 de aplicação):
     ```bash
     RDS_SG_ID=$(aws rds describe-db-instances --region us-east-2 \
       --db-instance-identifier portal-b2b-<env>-rds \
       --query "DBInstances[0].VpcSecurityGroups[0].VpcSecurityGroupId" --output text)

     aws rds restore-db-instance-to-point-in-time \
       --region us-east-2 \
       --source-db-instance-identifier portal-b2b-<env>-rds \
       --target-db-instance-identifier portal-b2b-<env>-rds-restored \
       --restore-time $(date -u -d '10 minutes ago' +%Y-%m-%dT%H:%M:%SZ) \
       --db-subnet-group-name portal-b2b-<env>-dbsubnet-group \
       --vpc-security-group-ids "$RDS_SG_ID" \
       --no-publicly-accessible
     ```
   - Validar a integridade das tabelas e roles executando consulta de contagem no endpoint do RDS restaurado (via túnel SSM).
4. **Restauração do Cluster de Mensageria:**
   - Inicializar as instâncias EC2 de mensageria e aplicação.
   - Verificar a formação do quórum de 3 nós (com TLS + SASL/SCRAM-SHA-256):
     ```bash
     rpk cluster info --brokers <MSG_PRIVATE_IP>:19092 \
       --tls-enabled --tls-truststore /opt/portal-b2b/certs/redpanda/ca.crt \
       --user admin --password '<SENHA_SECRETS_MANAGER>' --sasl-mechanism SCRAM-SHA-256
     ```
   - Executar o job de criação e verificação dos **31 tópicos oficiais** (15 de negócio de `CT-E09` + 16 extensões documentadas em `CONTRACTS.md`) com fator de replicação 3, `min.insync.replicas=2`, `max.message.bytes=262144`, Schema Registry em modo `BACKWARD` e TLS + SASL/SCRAM-SHA-256 via `scripts/aws-setup-redpanda-cluster.sh` e `scripts/init_topics.sh`, além de validar o serviço Redis (`6379`) na instância `compute_msg`.
5. **Deploy das Aplicações e Migrações:**
   - Executar os jobs de migração do repositório `zzMaverick/BDSD` via `scripts/aws-init-rds.sh` / `scripts/aws-migrate-rds.sh`.
   - Inicializar os containers de aplicação via `scripts/deploy.sh` (PoC local) ou `docker-compose.aws.yml --profile redpanda-cluster` + CI/CD rolling update (`app1` → `app2`, `RFI-15`).
   - Validar `/health/live`, `/health/ready` (agregador profundo verificando RDS, Redpanda e os 9 serviços — `RNF-05`) e `/version`.
6. **Reativação do Tráfego:**
   - Reconectar o ALB ao Target Group.
   - Validar que o health check profundo do ALB em `/health/ready` retorne HTTP 200 para `app1` e `app2`.
7. **Encerramento:** O líder de Infraestrutura declara o incidente encerrado após 15 minutos de operação contínua sem erros 5xx.

#### Responsáveis por Declaração/Encerramento de Incidentes (`RNF-41`, `D-13`):

| Escopo de Incidente | Equipe Responsável | Responsável Nominal / Plantão |
|---|---|---|
| Declaração/encerramento geral, rede AWS, EC2, ALB, Redpanda, observabilidade | **Infraestrutura** | Pedro Cardoso da Mata (titular) / Antoniel Brito Andrade / Flaelisnanda Dacio |
| PostgreSQL RDS, schemas, roles, migrações e restauração | **Banco de Dados** | Equipe de BD — [`zzMaverick/BDSD`](https://github.com/zzMaverick/BDSD) *(integrantes em [`docs/grupos_trabalho.md`](grupos_trabalho.md))* |
| Identidade, JWT, RBAC e LGPD | **Autenticação (Equipe A)** | Equipe de Autenticação — [`Matheus-Allvz/Identity-Service`](https://github.com/Matheus-Allvz/Identity-Service) *(integrantes em [`docs/grupos_trabalho.md`](grupos_trabalho.md))* |
| Contratos de eventos e APIs de domínio | **Equipes Produtoras** | Equipes de Domínio — ver [`docs/grupos_trabalho.md`](grupos_trabalho.md) |

### 7.4 Protocolo do Exercício de Recuperação (`RNF-37` — RTO ≤ 60 min)

Para comprovar objetivamente o requisito **RNF-37 (RTO ≤ 60 min)** em ambiente `hml`, a equipe dispõe do script automatizado [`scripts/aws-rto-exercise.sh`](../scripts/aws-rto-exercise.sh), que executa e cronometra em UTC cada fase na ordem estrita do runbook (`Rede → RDS → Redpanda → Aplicações → ALB /health/ready`), validando $\Delta T = T_{\text{fim}} - T_0 \le 60\text{ min}$ e gravando a evidência oficial em `docs/EVIDENCIA-EXERCICIO-RTO-<env>.md`:

```bash
# 1. Pré-validação sem impacto (valida Terraform e pré-requisitos)
./scripts/aws-rto-exercise.sh --env hml --mode dry-run

# 2. Exercício real de reconstrução das EC2 de aplicação (app1/app2) em hml
./scripts/aws-rto-exercise.sh --env hml --mode rebuild-app --operator "Pedro Cardoso da Mata"

# 3. Exercício completo do ambiente hml do zero (Rede -> RDS -> Redpanda -> Apps -> ALB)
./scripts/aws-rto-exercise.sh --env hml --mode full-env --operator "Pedro Cardoso da Mata"
```

> **Status de execução do exercício:** **CONCLUÍDO E APROVADO** em `2026-12-07` no ambiente `hml` (modo `full-env`), com RTO total bruto medido de **51,60 minutos** (≤ 60 min — tempo líquido de provisionamento automatizado ~25 min). Evidência completa com timestamps UTC reais em [`docs/EVIDENCIA-EXERCICIO-RTO-hml.md`](EVIDENCIA-EXERCICIO-RTO-hml.md).

#### Registro Formal de Decisões e Desvios Técnicos (`R6`, Seção 14):
- **Região AWS `us-east-2` vs `us-east-1` (`RES-02`):** adotada `us-east-2` (Ohio) por restrição de SCP da conta AWS acadêmica, preservando a mesma tabela de preços de `us-east-1` e o orçamento de US$ 500/mês.
- **PostgreSQL 17 vs PostgreSQL 16 (`INF-06`, `RES-08`, `D-02`):** atualizado para PostgreSQL 17 (RDS e local `postgres:17.6-alpine`) para paridade total com o Grupo de Banco de Dados ([`zzMaverick/BDSD`](https://github.com/zzMaverick/BDSD)), mantendo o banco lógico `portal_b2b`, as 9 roles DML dedicadas (`svc_*`) e a modelagem física sob jurisdição exclusiva da Equipe de BD.
- **31 Tópicos no Redpanda vs 15 (`CT-E09`):** os 15 tópicos oficiais de negócio permanecem integralmente criados com 3 partições e RF=3, acrescidos de 16 tópicos operacionais solicitados pelas equipes (issues #2, #3, #5, #8, #9, #10, #15 e #20 — sendo `empresa_atualizada` e `usuario_atualizado` com `cleanup.policy=compact`), todos documentados em `CONTRACTS.md`.
- **DNS Externo vs Hosted Zone Route 53 (`INF-03`, `D-04`):** em `integracao`, o domínio oficial (`portal-b2b.printf-pedro.com.br`) é resolvido via provedor DNS externo apontando para o ALB com certificado ACM válido (sem custo de Hosted Zone); o recurso `aws_route53_record` permanece mantido de forma opcional/condicional (`route53_zone_id`) em `modules/alb` para ambientes que optem por Route 53.
- **Demarcação de Jurisdição da Infraestrutura:** formalizada em [`docs/JURISDICAO-INFRA-E-DEMARCACAO-REQUISITOS.md`](JURISDICAO-INFRA-E-DEMARCACAO-REQUISITOS.md) e na Seção 4.3 de [`docs/03-REQUISITOS-PORTAL-B2B-v1.0.md`](03-REQUISITOS-PORTAL-B2B-v1.0.md).

---

## 8. Estimativa Detalhada de Custo Mensal (AWS `us-east-2`)

A estimativa considera operação contínua (730 horas/mês) na região `us-east-2` (Ohio — mesma tabela de preços de `us-east-1`, adotada conforme SCP da conta AWS), projetada para rigorosa conformidade com o teto de **US$ 500/mês** (RES-03).

### 8.1 Tabela de Custos Detalhada por Componente

| Componente | Tipo / Dimensionamento | Qtd | Preço Unitário Mensal | Custo Total Estimado (USD) | Premissas Adotadas |
|---|---|---|---|---|---|
| **EC2 Aplicação** | `t3.large` On-Demand (2 vCPU, 8 GB RAM) | 2 | US$ 60,74 | US$ 121,48 | Instâncias `app1` e `app2` ativas ininterruptamente. |
| **EC2 Mensageria** | `t3.large` On-Demand (2 vCPU, 8 GB RAM) | 1 | US$ 60,74 | US$ 60,74 | Hospedagem do broker `rp-2` dedicado. |
| **Armazenamento EBS** | EBS `gp3` 50 GB criptografado (3000 IOPS, 125 MB/s) | 3 | US$ 4,00 (US$ 0,08/GB) | US$ 12,00 | 50 GB para cada uma das 3 instâncias EC2. |
| **RDS PostgreSQL** | `db.t4g.medium` Multi-AZ (2 vCPU, 4 GB RAM) | 1 | US$ 106,58 | US$ 106,58 | PostgreSQL 17 com nó standby em AZ distinta (`integracao`, `hml` e `prod`). |
| **Armazenamento RDS** | Armazenamento gp3 Multi-AZ 50 GB | 1 | US$ 11,50 (US$ 0,23/GB Multi-AZ) | US$ 11,50 | Espaço inicial com expansão automática até 200 GB. |
| **RDS Backups** | Armazenamento de Backup Adicional | 50 GB | US$ 0,095/GB | US$ 4,75 | Retenção contínua de 7 dias (além do free tier de storage). |
| **Load Balancer (ALB)** | Application Load Balancer + LCUs básicas | 1 | US$ 22,50 (base + 1 LCU) | US$ 22,50 | Tráfego web com SSL offloading. |
| **NAT Gateway** | 1 NAT Gateway em `us-east-2a` + Processamento de Dados | 1 | US$ 32,85 (base) + US$ 9,00 (dados) | US$ 41,85 | Premissa PA-01: 1 NAT compartilhado em ambiente controlado. |
| **AWS Secrets Manager** | Segredos armazenados + Requisições de API | 5 segredos | US$ 0,40 / segredo | US$ 2,50 | `database`, `auth-jwt`, `redpanda`, `redis` e `usuarios-email` por ambiente. |
| **Amazon CloudWatch** | Logs ingeridos (10 GB) + Métricas + Alarmes | Diversos | US$ 0,50/GB logs + US$ 0,10/alarme | US$ 12,00 | 30 dias de retenção com expiração automática. |
| **AWS WAF** | Web ACL + 2 Regras Gerenciadas + Requisições | 1 Web ACL | US$ 5,00 (ACL) + US$ 2,00 (regras) + US$ 6,00 | US$ 13,00 | Inspeção na borda contra injeções e bots. |
| **DNS Público** | DNS externo (`portal-b2b.printf-pedro.com.br` → ALB) | 1 domínio | US$ 0,00 (AWS) | US$ 0,00 | Hosted Zone Route 53 não provisionada em `integracao` (suporte opcional em `modules/alb`). |
| **Amazon ECR** | Armazenamento de imagens de containers (18 repositórios) | 20 GB | US$ 0,10 / GB | US$ 2,00 | `gateway`, `frontends`, 9 serviços e 7 repositórios `frontend-*` (`IMMUTABLE` + `scan_on_push`). |
| **Transferência de Dados** | Egress para a Internet | 100 GB | US$ 0,09 / GB | US$ 9,00 | Volume médio de tráfego de saída. |
| **TOTAL ESTIMADO** | | | | **US$ 419,90** | **Margem de segurança: US$ 80,10 (16,0% abaixo de US$ 500)** |

---

## 9. Análise de Riscos Técnicos e Mitigações

| # | Risco Identificado | Severidade | Probabilidade | Impacto | Estratégia de Mitigação Arquitetural |
|---|---|---|---|---|---|
| **R-01** | Esgotamento de memória RAM nas EC2 de aplicação com 14 containers (9 APIs, front-ends consolidados, Gateway, Health-Aggregator, ADOT e 1 broker Redpanda — D-17). | Alta | Média | Travamento por OOM (*Out Of Memory*), degradação e reinicialização de containers. | Configuração rigorosa de limites de memória (`mem_limit`: 96m–384m por serviço e 1024m para Redpanda) no `docker-compose.aws.yml`; monitoramento contínuo no CloudWatch Dashboard. |
| **R-02** | Esgotamento do limite de conexões do PostgreSQL (limite de 100 conexões simultâneas). | Média | Alta | Erro `too many connections` rejeitando requisições de negócio. | Pool estrito de no máximo 5 conexões por microsserviço (RNF-10). Total teórico máximo: $9 \text{ serviços} \times 2 \text{ instâncias} \times 5 = 90$ conexões. |
| **R-03** | Assimetria de custos com NAT Gateway duplo em 2 AZs ultrapassando o orçamento de US$ 500. | Alta | Alta | Estouro orçamentário mensal (US$ 500) gerando alertas e bloqueios. | Premissa PA-01: Provisionamento de 1 NAT Gateway centralizado para ambientes não produtivos, mantendo custos estimados em US$ 419,90/mês. |
| **R-04** | Perda de quórum Raft no Redpanda caso duas instâncias sofram indisponibilidade simultânea. | Crítica | Baixa | Indisponibilidade de escrita e leitura de eventos em todos os microsserviços. | Distribuição física dos 3 nós entre `app1` (AZ A), `app2` (AZ B) e `compute_msg` (AZ A dedicada); persistência em discos EBS gp3 desacoplados do ciclo de vida das VMs. |
| **R-05** | Vazamento de credenciais ou segredos em imagens Docker ou repositórios Git. | Crítica | Baixa | Comprometimento de segurança da infraestrutura de banco e mensageria. | Varredura automatizada com Gitleaks em CI/CD; proibição de credenciais hardcoded; injeção dinâmica via AWS Secrets Manager. |
| **R-06** | Incompatibilidade de contratos de eventos Kafka entre equipes autônomas. | Média | Média | Falhas de desserialização e mensagens descartadas no DLT. | Schema Registry obrigatório na porta 18081 com política `BACKWARD`; validação de JSON Schema no envelope padronizado antes da publicação. |

---

## 10. Lista de Premissas Assumidas (PA-xx)

Conforme regras **R1** e **R2**, todas as definições operacionais não explicitadas no documento original foram consolidadas como premissas formais:

- **PA-01:** Utilização de um único NAT Gateway em `us-east-2a` para roteamento de saída das sub-redes privadas em ambientes de laboratório, integração e homologação, garantindo a permanência do custo total abaixo de US$ 500/mês (RES-03). Em ambiente de produção estrito com expansão orçamentária, um segundo NAT Gateway em `us-east-2b` poderá ser ativado.
- **PA-02:** A instância do RDS PostgreSQL Multi-AZ é provisionada no tipo `db.t4g.medium` (arquitetura AWS Graviton2, 2 vCPU, 4 GB RAM) oferecendo excelente relação custo/benefício, suporte a até 100 conexões simultâneas e latência reduzida.
- **PA-03:** O domínio público oficial (`portal-b2b.printf-pedro.com.br`) é resolvido via provedor DNS externo apontando para o DNS estável do Application Load Balancer (ALB). O módulo Terraform `modules/alb` mantém o recurso opcional `aws_route53_record` (`route53_zone_id`) caso um ambiente futuro utilize Hosted Zone no Amazon Route 53 (`INF-03`, `D-04`).
- **PA-04:** O container unificado `frontends` (escutando em `0.0.0.0:80`) executa dentro das instâncias EC2 de aplicação e é servido através de `/` e dos 7 subcaminhos oficiais sob o gateway reverso; a escolha tecnológica interna da aplicação web pertence à equipe de UX/UI ([`HugoParzival007/portal-b2b-UI-UX`](https://github.com/HugoParzival007/portal-b2b-UI-UX)).
- **PA-05:** A autenticação oficial do Identity-Service ([`Matheus-Allvz/Identity-Service`](https://github.com/Matheus-Allvz/Identity-Service)) utiliza JWT assinado com algoritmo assimétrico RS256 e exposição da chave pública em `/.well-known/jwks.json` (roteada pelo Gateway). O segredo padrão provisionado no módulo `modules/secrets` (`auth-jwt`) e no kit local utiliza `HS256` (`jwt_secret_key`) como baseline compatível para testes locais e serviços que ainda não migraram para JWKS/RS256.
- **PA-06:** O Schema Registry embutido do cluster Redpanda (porta 18081) opera com política `BACKWARD` cobrindo os **31 tópicos oficiais** (15 de negócio + 16 extensões documentadas em `CONTRACTS.md`).
- **PA-07:** Para o quórum Raft do Redpanda, os nós `rp-0` e `rp-1` residem respectivamente nas instâncias `app1` e `app2`, enquanto `rp-2` opera na instância dedicada de mensageria, assegurando fator de replicação 3 e ISR mínimo de 2 (RNF-42).
- **PA-08:** O banco físico RDS PostgreSQL 17 mantém o banco lógico único `portal_b2b`, com roles DML dedicadas (`svc_*`) por microsserviço e toda a modelagem física (schemas, tabelas, RLS e migrations) sob jurisdição exclusiva da Equipe de Banco de Dados em [`zzMaverick/BDSD`](https://github.com/zzMaverick/BDSD).
- **PA-09:** A criação e alteração de tabelas e índices é vedada em tempo de execução para os microsserviços, sendo executada exclusivamente pelo pipeline de migrations do `zzMaverick/BDSD` (`scripts/aws-migrate-rds.sh` via SSM na `app1`) e pela role `portal_ddl` (SW-06, RFI-09.2).
- **PA-10:** A modelagem, tabelas e restrições DDL da trilha de auditoria (`RNF-24`) são mantidas pela Equipe de Banco de Dados em [`zzMaverick/BDSD`](https://github.com/zzMaverick/BDSD); a Infraestrutura garante a preservação dessas permissões ao reaplicar `GRANT`s no pipeline de migrations.
- **PA-11:** Em ambiente local (PoC), o Application Load Balancer é emulado por um container Nginx de borda escutando em `localhost:8080` (HTTP) e `localhost:8443` (HTTPS autoassinado), distribuindo requisições entre `app1` e `app2` com inserção do cabeçalho `X-Served-By`.
- **PA-12:** A retenção de logs no CloudWatch é parametrizada em exatamente 30 dias (RNF-36) com descarte automático de eventos antigos.
- **PA-13:** As regras gerenciadas pelo AWS WAF no ALB englobam `AWSManagedRulesCommonRuleSet` e `AWSManagedRulesKnownBadInputsRuleSet` com contagem e bloqueio ativos.
- **PA-14:** O orçamento configurado no AWS Budgets dispara notificações automáticas via Amazon SNS para a equipe de infraestrutura ao atingir 80% do teto mensal previsto (US$ 400).
- **PA-15:** Certificados TLS para os ambientes em nuvem são gerenciados sem custo adicional pelo AWS Certificate Manager (ACM), associados aos listeners HTTPS dos ALBs.

---

## 11. O Que a PoC NÃO Prova

Embora a PoC (Prova de Conceito) local em Docker Compose valide a lógica de negócio distribuída, a compatibilidade de contratos, a orquestração multi-serviços e a tolerância funcional a falhas, existem restrições fundamentais inerentes ao ambiente simulado que **apenas a infraestrutura AWS real é capaz de provar:**

1. **Alta Disponibilidade e Latência Multi-AZ Real:** Na PoC, todos os containers rodam no mesmo kernel e barramento de hardware local. A PoC não simula a latência de rede inter-AZ (0,8 ms - 2,0 ms na AWS), eventuais partições de rede reais (*network splits*) ou degradações de comutação física.
2. **Failover de DNS e Comutação do RDS Multi-AZ:** O failover local de banco é de responsabilidade do Grupo de Banco de Dados (`RFI-08.2` — não empacotado neste kit de infraestrutura). Na AWS, o failover do RDS Multi-AZ envolve comutação automática de registro CNAME interno gerenciado pela AWS, perda temporária de sockets TCP e reconexão coordenada via pool de aplicações.
3. **Escala e Throughput Real de I/O de Disco (EBS gp3):** A PoC utiliza o sistema de arquivos do sistema operacional hospedeiro. O comportamento de *burst* de IOPS, *throttling* de volume EBS gp3 a 3000 IOPS / 125 MB/s e latências de gravação síncrona do PostgreSQL e Redpanda sob carga real só podem ser aferidos na nuvem.
4. **Comportamento sob Ataques e Regras de Borda (WAF/DDoS):** A PoC utiliza Nginx básico com `limit_req`. A eficácia contra ataques complexos de camada 7 (SQLi, XSS, bots distribuídos) depende das assinaturas atualizadas do AWS WAF e do AWS Shield Standard.
5. **Comutação de Certificados e Ciclo de Vida ACM:** A PoC emprega certificados estáticos autoassinados com bypass de verificação (`curl -k`). O provisionamento automático, validação DNS e rotação transparente promovidos pelo AWS Certificate Manager (ACM) só existem na AWS.
6. **Políticas de IAM e Segurança de Instância Real:** No Docker local, a comunicação inter-container depende de redes de bridge. Na AWS, a autorização depende de credenciais temporárias providas pelo serviço de metadados da instância (IMDSv2) validadas pelo AWS IAM.
7. **Desempenho sob Carga Extrema Concorrente:** A capacidade de sustentar 200 usuários concorrentes simultâneos com 100 req/s e 20 eventos/s distribuídos de forma equilibrada entre duas máquinas virtuais `t3.large` físicas requer validação empírica em ambiente de homologação (`hml`).

---

## 12. Autoverificação Informativa da Etapa 1 (Regra R10)

Em estrito cumprimento à regra **R10**, apresenta-se a relação dos identificadores de requisitos cobertos e analisados nesta etapa arquitetural:

### IDs Cobertos Nesta Etapa (Análise Arquitetural, Mapeamento e Desenho)
- **Requisitos de Nuvem e Infraestrutura (INF):** `INF-01`, `INF-02`, `INF-03`, `INF-04`, `INF-05`, `INF-06`, `INF-07`, `INF-08`, `INF-09`, `INF-10`, `INF-11`, `INF-12`.
- **Requisitos Não Funcionais Críticos (RNF):** `RNF-01`, `RNF-02`, `RNF-03`, `RNF-04`, `RNF-05`, `RNF-06`, `RNF-07`, `RNF-08`, `RNF-09`, `RNF-10`, `RNF-11`, `RNF-12`, `RNF-13`, `RNF-14`, `RNF-15`, `RNF-16`, `RNF-17`, `RNF-18`, `RNF-19`, `RNF-20`, `RNF-21`, `RNF-22`, `RNF-23`, `RNF-24`, `RNF-25`, `RNF-26`, `RNF-27`, `RNF-28`, `RNF-29`, `RNF-30`, `RNF-31`, `RNF-32`, `RNF-33`, `RNF-34`, `RNF-35`, `RNF-36`, `RNF-37`, `RNF-38`, `RNF-39`, `RNF-40`, `RNF-41`, `RNF-42`, `RNF-43`.
- **Restrições Arquiteturais Globais (RES):** `RES-01`, `RES-02`, `RES-03`, `RES-04`, `RES-05`, `RES-06`, `RES-07`, `RES-08`, `RES-09`, `RES-10`, `RES-11`, `RES-12`, `RES-13`, `RES-14`.
- **Decisões e Pendências Consolidadas (D):** `D-01` a `D-19`.
- **Premissas Assumidas:** `PA-01` a `PA-15`.

### IDs Não Cobertos Diretamente Nesta Etapa (Destinados à Implementação de Código)
- *Código Terraform concreto:* Implementado em [`terraform/`](../terraform/).
- *Implementação de APIs, Front-ends e Ambiente Local:* Implementados na raiz do repositório ([`docker-compose.yml`](../docker-compose.yml), [`services/`](../services/), [`gateway/`](../gateway/), [`frontends/`](../frontends/) — `RF-01` a `RF-18`, `SW-01` a `SW-08`, `CT-A01` a `CT-A08`, `CT-E01` a `CT-E09`).
- *Critérios de Aceite Globais (CA) e Suíte Independente de Testes:* A validação de infraestrutura local/estática é executada via [`scripts/infra-check.sh`](../scripts/infra-check.sh); a suíte independente de testes funcionais, carga k6 e cálculo oficial de conformidade (`C`, `C_AWS`, `C_CA`) pertencem ao Grupo de Teste ([`AmandaBfa/AED---Processo-e-Artefato-SD-`](https://github.com/AmandaBfa/AED---Processo-e-Artefato-SD-)), conforme [`docs/JURISDICAO-INFRA-E-DEMARCACAO-REQUISITOS.md`](JURISDICAO-INFRA-E-DEMARCACAO-REQUISITOS.md).

*(Observação: Em conformidade com a Regra R11, nenhuma nota ou porcentagem de conformidade foi atribuída nesta autoverificação).*
