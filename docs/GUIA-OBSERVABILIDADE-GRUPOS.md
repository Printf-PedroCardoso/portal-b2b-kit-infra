# Guia Prático de Observabilidade para os Grupos de Domínio

Este guia explica o que a **Equipe de Infraestrutura já entrega automaticamente** na AWS e os **3 ajustes obrigatórios** que cada equipe precisa fazer no seu microsserviço para cumprir 100% dos requisitos de observabilidade (**RNF-29 a RNF-36**, **RF-15**, **SW-07**, **RNF-27**).

> **Importante:** nenhum grupo precisa configurar credenciais AWS, IAM ou SDK da AWS dentro do seu serviço. Toda a coleta e exportação para CloudWatch e AWS X-Ray é feita pela infraestrutura via padrões abertos (**JSON em `stdout`**, **Prometheus `/metrics`** e **OpenTelemetry OTLP**).

---

## 1. O que a Infraestrutura já entrega automaticamente

Ao fazer deploy da sua imagem no ECR (conforme `docs/GUIA-DEPLOY-GRUPOS.md`), o ambiente AWS (`docker-compose.aws.yml`) já fornece automaticamente:

| Camada | O que já está pronto | Onde conferir na AWS |
|---|---|---|
| **Logs Centralizados** (`RNF-29`, `RNF-36`) | Todo `stdout`/`stderr` do container é enviado via driver `awslogs` para `/aws/ec2/portal-b2b/<env>/apps` com retenção de **30 dias** e criptografia **KMS**. | CloudWatch → Logs → Log groups |
| **Infraestrutura & Banco** (`RNF-30`, `RNF-33`, `RNF-34`) | CloudWatch Agent (CPU, Memória, Disco, Rede das EC2), logs/métricas do RDS PostgreSQL, Consumer Lag do Redpanda e Dashboard consolidado. | CloudWatch → Dashboards → `portal-b2b-<env>-observability` |
| **Scraping de Métricas** (`RNF-31`) | Sidecar **ADOT Collector** faz scrape automático de `GET /metrics` na porta do seu serviço a cada 60s e publica em `PortalB2B/<env>`. | CloudWatch → Metrics → `PortalB2B/<env>` |
| **Tracing Distribuído** (`RNF-32`) | Sidecar **ADOT Collector** escuta OTLP em `http://adot-collector:4318` (HTTP) e `4317` (gRPC) e exporta traces para o **AWS X-Ray**. | CloudWatch → X-Ray traces → Service map |
| **Variáveis de Ambiente** | Já injetadas automaticamente no container: `OTEL_SERVICE_NAME`, `OTEL_EXPORTER_OTLP_ENDPOINT=http://adot-collector:4318`, `OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf`, `ENVIRONMENT`. | `docker-compose.aws.yml` |
| **Alertas** (`RNF-35`) | Alarmes automáticos para `UnHealthyHostCount >= 1`, `DatabaseConnections > 80` e `ConsumerLag > 1000` conectados ao SNS. | CloudWatch → Alarms |

---

## 2. Checklist: Os 3 Ajustes Obrigatórios na sua Aplicação

### Ajuste 1 — Logs JSON em `stdout` com `correlationId` e sem dados sensíveis (`SW-07`, `RF-15`, `RNF-27`)

- Escreva todos os logs em **JSON linha a linha** em `stdout` (nunca grave em arquivo local dentro do container).
- Leia o header `X-Correlation-Id` de toda requisição HTTP recebida (gere um UUID se ausente), devolva-o na resposta e propague-o em chamadas HTTP e eventos Kafka (`correlationId` no envelope).
- **LGPD (`RNF-27`):** nunca logue senhas, tokens JWT, chaves secretas ou dados pessoais sensíveis.

Formato mínimo esperado de cada linha de log:

```json
{
  "timestamp": "2026-11-30T14:00:00.000000+00:00",
  "level": "INFO",
  "service": "pedidos-service",
  "correlationId": "a1b2c3d4-...",
  "message": "Pedido criado com sucesso"
}
```

> **Python / FastAPI:** você pode reutilizar diretamente [`services/common/logger.py`](../services/common/logger.py) do kit.

---

### Ajuste 2 — Endpoint `GET /metrics` em formato Prometheus (`RNF-31`)

O ADOT Collector coleta `GET http://<seu-servico>:<sua-porta>/metrics` a cada 60s. O endpoint **não pode ser mockado** — deve expor métricas reais de:
- **Contagem de requisições e erros por rota:** `http_requests_total` com labels `service`, `method`, `path`, `status_code` *(no CloudWatch EMF são exportadas as dimensões `service`, `path` e `status_code` para controle de cardinalidade)*.
- **Histograma de latência por rota:** `http_request_duration_seconds` com labels `service`, `method`, `path` *(no CloudWatch EMF: `service` e `path`)*.

> **Atenção à cardinalidade:** use sempre o template da rota (ex.: `/api/v1/pedidos/{id}`) no label `path`, nunca o UUID bruto.

#### Snippet pronto (Python / FastAPI)

Adicione ao `requirements.txt`:

```txt
prometheus-client==0.20.0
```

Configure o middleware e o endpoint (ou importe diretamente `setup_telemetry(app, SERVICE_NAME)` de [`services/common/telemetry.py`](../services/common/telemetry.py)):

```python
import time
from fastapi import FastAPI, Request, Response
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest

SERVICE_NAME = "seu-servico"

HTTP_REQUESTS_TOTAL = Counter(
    "http_requests_total",
    "Total de requisicoes HTTP",
    ["service", "method", "path", "status_code"],
)

HTTP_REQUEST_DURATION_SECONDS = Histogram(
    "http_request_duration_seconds",
    "Latencia das requisicoes HTTP em segundos",
    ["service", "method", "path"],
)

def register_metrics(app: FastAPI):
    @app.middleware("http")
    async def metrics_middleware(request: Request, call_next):
        if request.url.path == "/metrics":
            return await call_next(request)
        start = time.perf_counter()
        status_code = 500
        try:
            response = await call_next(request)
            status_code = response.status_code
            return response
        finally:
            route = request.scope.get("route")
            path = route.path if route and getattr(route, "path", None) else request.url.path
            HTTP_REQUESTS_TOTAL.labels(
                service=SERVICE_NAME, method=request.method, path=path, status_code=str(status_code)
            ).inc()
            HTTP_REQUEST_DURATION_SECONDS.labels(
                service=SERVICE_NAME, method=request.method, path=path
            ).observe(time.perf_counter() - start)

    @app.get("/metrics", include_in_schema=False)
    async def metrics():
        return Response(content=generate_latest(), media_type=CONTENT_TYPE_LATEST)
```

#### Outras stacks (referência rápida)
- **Node.js (Express/NestJS):** pacote `prom-client` com `Counter` (`http_requests_total`) e `Histogram` (`http_request_duration_seconds`) expostos em `GET /metrics`.
- **Java (Spring Boot):** `spring-boot-starter-actuator` + `micrometer-registry-prometheus` (expor `/metrics` ou mapear `/actuator/prometheus` em `/metrics`).
- **Go:** `github.com/prometheus/client_golang/prometheus/promhttp` em `GET /metrics`.

---

### Ajuste 3 — OpenTelemetry (OTLP → X-Ray) + propagação `traceparent` no Kafka (`RNF-32`)

Para que o **Service Map** do AWS X-Ray conecte a jornada completa entre múltiplos microsserviços (HTTP + Kafka):
1. Inicialize o SDK OpenTelemetry lendo `OTEL_SERVICE_NAME` e `OTEL_EXPORTER_OTLP_ENDPOINT` (já injetados pelo Compose na AWS).
2. Use `AwsXRayIdGenerator` para gerar Trace IDs compatíveis com o AWS X-Ray.
3. Instrumente seu servidor HTTP e seu cliente HTTP (ex.: `requests` / `httpx` / `axios` / `RestTemplate`).
4. Ao publicar/consumir eventos no Kafka/Redpanda, propague o header W3C `traceparent` (no header da mensagem Kafka e/ou no envelope JSON).

#### Snippet pronto (Python / FastAPI)

Adicione ao `requirements.txt`:

```txt
opentelemetry-api==1.25.0
opentelemetry-sdk==1.25.0
opentelemetry-exporter-otlp-proto-http==1.25.0
opentelemetry-instrumentation-fastapi==0.46b0
opentelemetry-instrumentation-requests==0.46b0
opentelemetry-sdk-extension-aws==2.0.1
```

Inicialização no startup do FastAPI (já pronta em [`services/common/telemetry.py`](../services/common/telemetry.py)):

```python
import os
from opentelemetry import trace
from opentelemetry.exporter.otlp.proto.http.trace_exporter import OTLPSpanExporter
from opentelemetry.instrumentation.fastapi import FastAPIInstrumentor
from opentelemetry.instrumentation.requests import RequestsInstrumentor
from opentelemetry.sdk.extension.aws.trace import AwsXRayIdGenerator
from opentelemetry.sdk.resources import Resource
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import BatchSpanProcessor

def setup_otel(app, service_name: str):
    resource = Resource.create({
        "service.name": os.getenv("OTEL_SERVICE_NAME", service_name),
        "deployment.environment": os.getenv("ENVIRONMENT", "local"),
    })
    provider = TracerProvider(resource=resource, id_generator=AwsXRayIdGenerator())

    endpoint = os.getenv("OTEL_EXPORTER_OTLP_ENDPOINT", "").strip()
    if endpoint:
        traces_url = endpoint if endpoint.endswith("/v1/traces") else f"{endpoint.rstrip('/')}/v1/traces"
        provider.add_span_processor(BatchSpanProcessor(OTLPSpanExporter(endpoint=traces_url)))

    trace.set_tracer_provider(provider)
    RequestsInstrumentor().instrument()
    FastAPIInstrumentor.instrument_app(app, excluded_urls="/health,/health/live,/health/ready,/metrics")
```

Propagação de `traceparent` em eventos Kafka (produtor e consumidor):

```python
from opentelemetry import trace
from opentelemetry.trace.propagation.tracecontext import TraceContextTextMapPropagator

propagator = TraceContextTextMapPropagator()

# No produtor Kafka:
carrier = {}
propagator.inject(carrier)
# Inclua `carrier` nos headers Kafka (encode UTF-8) e/ou no campo "traceparent" do envelope JSON.

# No consumidor Kafka:
parent_ctx = propagator.extract(carrier=event_headers_ou_envelope)
tracer = trace.get_tracer("seu-servico")
with tracer.start_as_current_span("kafka.consume nome_do_evento", context=parent_ctx):
    # processar evento
    ...
```

> **Outras stacks:** use `@opentelemetry/sdk-node` + `@opentelemetry/exporter-trace-otlp-http` + `@opentelemetry/id-generator-aws-xray` (Node.js) ou o agente Java `opentelemetry-javaagent.jar` (Java — instrumenta HTTP e Kafka automaticamente sem alterar código).

---

## 3. Como Testar Localmente

1. Suba o serviço localmente e faça 2 ou 3 requisições passando um `X-Correlation-Id` fixo:
   ```bash
   curl -i -H "X-Correlation-Id: teste-obs-123" http://localhost:<PORTA>/health/ready
   ```
2. Verifique os **logs no terminal (`stdout`)**: confirme que saiu JSON válido contendo `"correlationId": "teste-obs-123"` e nenhum dado sensível.
3. Verifique **`GET /metrics`**:
   ```bash
   curl -s http://localhost:<PORTA>/metrics | grep -E "http_requests_total|http_request_duration_seconds"
   ```
   Confirme que o contador incrementa a cada chamada e que existem linhas `_bucket`, `_sum` e `_count` do histograma.
4. Confirme que o serviço **sobe normalmente mesmo sem `OTEL_EXPORTER_OTLP_ENDPOINT` definido** (degradação graciosa em desenvolvimento local).

---

## 4. Como Conferir na AWS após o Deploy

1. **CloudWatch Logs Insights (`RNF-29` / `RF-15`):**
   - Acesse **CloudWatch → Logs → Logs Insights**, selecione o Log Group `/aws/ec2/portal-b2b/integracao/apps` e execute:
     ```sql
     fields @timestamp, service, level, correlationId, message
     | filter correlationId = "SEU-CORRELATION-ID"
     | sort @timestamp asc
     ```
2. **CloudWatch Dashboard (`RNF-30`, `RNF-33`, `RNF-34`):**
   - Acesse **CloudWatch → Dashboards → `portal-b2b-integracao-observability`** para visualizar CPU/Memória/Disco/Rede das EC2, métricas do ALB, conexões/CPU/latência do RDS e `ConsumerLag` do Redpanda.
3. **Métricas de Aplicação (`RNF-31`):**
   - Acesse **CloudWatch → Metrics → All metrics → `PortalB2B/integracao`** e verifique `http_requests_total` e `http_request_duration_seconds` por `service` e `path`.
4. **AWS X-Ray (`RNF-32`):**
   - Acesse **CloudWatch → X-Ray traces → Service map** e **Traces** para visualizar o grafo distribuído e a latência ponta a ponta entre os serviços.
