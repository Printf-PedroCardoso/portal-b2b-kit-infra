# CATÁLOGO DE CONTRATOS DE EVENTOS — PORTAL B2B DISTRIBUÍDO
**Versão:** 1.0 (CT-E08)  
**Schema Registry:** Redpanda embutido (local: `http://localhost:18081` ou `rp-0:18081`; AWS: `http://<MSG_PRIVATE_IP>:18081`)  
**Política de Compatibilidade:** `BACKWARD` (CT-E07)  
**Partições por Tópico:** 3 nos 31 tópicos oficiais (CT-E09); 1 nos 9 tópicos DLT  
**Fator de Replicação:** 3 (`min.insync.replicas=2` / quórum Raft majoritário 2/3 - RNF-42)  
**Limite de Payload por Evento:** 256 KB (`max.message.bytes=262144` - RNF-11)  
**Retenção:** 7 dias (`retention.ms=604800000` - RNF-43); DLTs 14 dias (`1209600000`); `empresa_atualizada` e `usuario_atualizado` com `cleanup.policy=compact` (issues #15, #20)  

---

## 1. Envelope Padrão Obrigatório (CT-E01)

Todos os eventos emitidos pelos microsserviços utilizam o seguinte envelope estrito em formato JSON:

```json
{
  "eventId": "uuid (identificador único do evento)",
  "eventType": "nome_do_topico",
  "eventVersion": "1.0",
  "timestamp": "ISO-8601 UTC (ex: 2026-10-22T20:30:00.000Z)",
  "source": "nome-do-servico-produtor",
  "correlationId": "uuid para rastreabilidade ponta a ponta (RF-15)",
  "aggregateId": "id da entidade de negócio (chave de partição - CT-E02)",
  "payload": {}
}
```

---

## 2. Matriz dos 31 Tópicos Oficiais (CT-E08, CT-E09)

### 2.1 Tópicos de Negócio (1 a 15)

| # | Nome do Tópico | Serviço Dono (Produtor) | Serviços Consumidores | Chave de Partição (`aggregateId`) |
|---|---|---|---|---|
| 1 | `empresa_cadastrada` | `usuarios-service` | `fornecimentos-service`, `demanda-service`, `transportadoras-service` | `empresaId` |
| 2 | `produto_cadastrado` | `produtos-service` | `fornecimentos-service`, `demanda-service`, `mercado-service`, `pedidos-service` | `produtoId` |
| 3 | `fornecimento_criado` | `fornecimentos-service` | `mercado-service`, `produtos-service`, `pedidos-service` | `fornecimentoId` |
| 4 | `estoque_atualizado` | `fornecimentos-service` | `mercado-service`, `pedidos-service` | `fornecimentoId` |
| 5 | `demanda_criada` | `demanda-service` | `mercado-service` | `demandaId` |
| 6 | `demanda_recorrente_gerada` | `demanda-service` | `mercado-service` | `demandaRecorrenteId` |
| 7 | `modo_negociacao_definido` | `mercado-service` | `negociacao-service` | `negociacaoId` |
| 8 | `leilao_iniciado` | `mercado-service` | `negociacao-service` | `negociacaoId` |
| 9 | `lance_realizado` | `negociacao-service` | — (nenhum serviço na v1) | `negociacaoId` |
| 10 | `negociacao_fechada` | `negociacao-service` | `pedidos-service`, `mercado-service` | `negociacaoId` |
| 11 | `pedido_criado` | `pedidos-service` | `logistica-service`, `fornecimentos-service` | `pedidoId` |
| 12 | `pedido_atualizado` | `pedidos-service` | `logistica-service`, `transportadoras-service`, `fornecimentos-service`, `negociacao-service` | `pedidoId` |
| 13 | `solicitacao_frete_criada` | `logistica-service` | `transportadoras-service`, `pedidos-service` | `solicitacaoFreteId` |
| 14 | `cotacao_recebida` | `transportadoras-service` | `logistica-service` | `solicitacaoFreteId` |
| 15 | `frete_selecionado` | `logistica-service` | `pedidos-service`, `transportadoras-service` | `pedidoId` |

### 2.2 Tópicos de Governança e Segurança — Identity-Service (16 a 18, issue #2; 29, issue #10; 30, issue #15; 31, issue #20)

| # | Nome do Tópico | Serviço Dono (Produtor) | Serviços Consumidores | Chave de Partição (`aggregateId`) |
|---|---|---|---|---|
| 16 | `tenant_bloqueado` | `usuarios-service` | Serviços de domínio / auditoria | `tenantId` |
| 17 | `usuario_bloqueado` | `usuarios-service` | Serviços de domínio / auditoria | `usuarioId` |
| 18 | `sessao_comprometida` | `usuarios-service` | Serviços de domínio / auditoria | `usuarioId` |
| 29 | `usuario_cadastrado` *(EV-05, sem PII: `user_id`, `tenant_id`, `group_id`, `created_by_user_id`, `created_at`)* | `usuarios-service` | Serviços de domínio / auditoria | `user_id` |
| 30 | `empresa_atualizada` *(EV-06, `cleanup.policy=compact`, estado completo do tenant sem tombstones)* | `usuarios-service` | Serviços de domínio que mantêm cópia local de empresas | `tenant_id` |
| 31 | `usuario_atualizado` *(EV-07, `cleanup.policy=compact`, estado da conta do usuário sem PII)* | `usuarios-service` | Serviços de domínio / auditoria | `user_id` |

> **Observabilidade (W3C Trace Context):** os eventos emitidos pelo `usuarios-service` propagam o cabeçalho Kafka `traceparent` quando `OTEL_EXPORTER_OTLP_ENDPOINT` está ativo.

### 2.3 Tópicos de Logística e Transporte (19 a 22, issue #5)

| # | Nome do Tópico | Serviço Dono (Produtor) | Serviços Consumidores | Chave de Partição (`aggregateId`) |
|---|---|---|---|---|
| 19 | `rastreio_atualizado` | `transportadoras-service` | `logistica-service` | `pedidoId` |
| 20 | `entrega_concluida` | `logistica-service` | `pedidos-service` | `pedidoId` |
| 21 | `frete_indisponivel` | `logistica-service` | `pedidos-service` | `pedidoId` |
| 22 | `relogio_ajustado` | `logistica-service` | `transportadoras-service` | `"relogio"` |

### 2.4 Tópicos de Fornecimento e Produtos (23 a 26, issue #8)

| # | Nome do Tópico | Serviço Dono (Produtor) | Serviços Consumidores | Chave de Partição (`aggregateId`) |
|---|---|---|---|---|
| 23 | `produto_atualizado` | `produtos-service` | `fornecimentos-service`, `mercado-service`, `pedidos-service`, `demanda-service` | `produtoId` |
| 24 | `produto_excluido` | `produtos-service` | `fornecimentos-service`, `demanda-service` | `produtoId` |
| 25 | `fornecimento_atualizado` | `fornecimentos-service` | `mercado-service` | `fornecimentoId` |
| 26 | `reserva_estoque_recusada` | `fornecimentos-service` | `pedidos-service` | `pedidoId` |

### 2.5 Tópicos de Compra, Demanda e Mercado (27, issue #9)

| # | Nome do Tópico | Serviço Dono (Produtor) | Serviços Consumidores | Chave de Partição (`aggregateId`) |
|---|---|---|---|---|
| 27 | `demanda_cancelada` | `demanda-service` | `mercado-service` | `demandaId` |

### 2.6 Tópicos de Negociação e Pedidos (28, issue #3)

| # | Nome do Tópico | Serviço Dono (Produtor) | Serviços Consumidores | Chave de Partição (`aggregateId`) |
|---|---|---|---|---|
| 28 | `pedido_temporario_solicitado` | `negociacao-service` | `pedidos-service` | `negociacaoId` |

### Tópicos de Falha / Dead Letter (CT-E06)
Cada serviço consumidor possui seu respectivo tópico DLT para mensagens não processáveis após 3 tentativas:
- `usuarios.dlt`
- `produtos.dlt`
- `fornecimentos.dlt`
- `demanda.dlt`
- `mercado.dlt`
- `negociacao.dlt`
- `pedidos.dlt`
- `logistica.dlt`
- `transportadoras.dlt`
