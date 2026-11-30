import os
import time
from typing import Any, Dict, Optional

from fastapi import FastAPI, Request, Response
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest

from .logger import setup_logger

logger = setup_logger("telemetry")

# Métricas Prometheus reais (RNF-31)
HTTP_REQUESTS_TOTAL = Counter(
    "http_requests_total",
    "Total de requisicoes HTTP por servico, metodo, rota e status",
    ["service", "method", "path", "status_code"],
)

HTTP_REQUEST_DURATION_SECONDS = Histogram(
    "http_request_duration_seconds",
    "Latencia das requisicoes HTTP em segundos por servico, metodo e rota",
    ["service", "method", "path"],
    buckets=(0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0),
)

_otel_initialized = False


def _resolve_route_path(request: Request) -> str:
    route = request.scope.get("route")
    if route is not None and getattr(route, "path", None):
        return route.path
    return request.url.path


def setup_telemetry(app: FastAPI, service_name: str) -> None:
    """
    Configura observabilidade real no servico FastAPI:
    - Metricas Prometheus reais em GET /metrics (RNF-31)
    - Tracing distribuido OpenTelemetry -> ADOT -> AWS X-Ray (RNF-32)
    """
    global _otel_initialized

    @app.middleware("http")
    async def prometheus_metrics_middleware(request: Request, call_next):
        if request.url.path == "/metrics":
            return await call_next(request)

        start = time.perf_counter()
        status_code = 500
        try:
            response = await call_next(request)
            status_code = response.status_code
            return response
        finally:
            duration = time.perf_counter() - start
            path = _resolve_route_path(request)
            method = request.method
            HTTP_REQUESTS_TOTAL.labels(
                service=service_name,
                method=method,
                path=path,
                status_code=str(status_code),
            ).inc()
            HTTP_REQUEST_DURATION_SECONDS.labels(
                service=service_name,
                method=method,
                path=path,
            ).observe(duration)

    @app.get("/metrics", include_in_schema=False)
    async def metrics():
        return Response(content=generate_latest(), media_type=CONTENT_TYPE_LATEST)

    # OpenTelemetry (RNF-32) — degradacao graciosa se libs ou endpoint nao estiverem configurados
    try:
        from opentelemetry import trace
        from opentelemetry.exporter.otlp.proto.http.trace_exporter import OTLPSpanExporter
        from opentelemetry.instrumentation.fastapi import FastAPIInstrumentor
        from opentelemetry.instrumentation.requests import RequestsInstrumentor
        from opentelemetry.sdk.resources import Resource
        from opentelemetry.sdk.trace import TracerProvider
        from opentelemetry.sdk.trace.export import BatchSpanProcessor

        if not _otel_initialized:
            resource = Resource.create(
                {
                    "service.name": os.getenv("OTEL_SERVICE_NAME", service_name),
                    "deployment.environment": os.getenv("ENVIRONMENT", "local"),
                }
            )

            id_generator = None
            try:
                from opentelemetry.sdk.extension.aws.trace import AwsXRayIdGenerator

                id_generator = AwsXRayIdGenerator()
            except ImportError:
                pass

            provider = (
                TracerProvider(resource=resource, id_generator=id_generator)
                if id_generator is not None
                else TracerProvider(resource=resource)
            )

            otlp_endpoint = os.getenv("OTEL_EXPORTER_OTLP_ENDPOINT", "").strip()
            if otlp_endpoint:
                traces_url = (
                    otlp_endpoint
                    if otlp_endpoint.endswith("/v1/traces")
                    else f"{otlp_endpoint.rstrip('/')}/v1/traces"
                )
                exporter = OTLPSpanExporter(endpoint=traces_url)
                provider.add_span_processor(BatchSpanProcessor(exporter))
                logger.info(
                    f"OpenTelemetry OTLP habilitado para '{service_name}' -> {traces_url}"
                )

            trace.set_tracer_provider(provider)
            RequestsInstrumentor().instrument()
            _otel_initialized = True

        FastAPIInstrumentor.instrument_app(app, excluded_urls="/health,/health/live,/health/ready,/metrics")
    except Exception as exc:
        logger.warning(f"OpenTelemetry nao inicializado ({exc}). Prosseguindo apenas com metricas Prometheus.")


def inject_trace_context(carrier: Optional[Dict[str, str]] = None) -> Dict[str, str]:
    """
    Injeta headers W3C Trace Context (traceparent/tracestate) em um dicionario
    para propagacao em eventos Kafka/Redpanda (RNF-32).
    """
    target: Dict[str, str] = {} if carrier is None else carrier
    try:
        from opentelemetry.trace.propagation.tracecontext import TraceContextTextMapPropagator

        TraceContextTextMapPropagator().inject(target)
    except Exception:
        pass
    return target


def extract_trace_context(carrier: Optional[Dict[str, Any]]):
    """
    Extrai contexto W3C Trace Context (traceparent/tracestate) de um evento recebido.
    """
    if not carrier:
        return None
    try:
        from opentelemetry.trace.propagation.tracecontext import TraceContextTextMapPropagator

        str_carrier = {k: str(v) for k, v in carrier.items() if isinstance(k, str) and v is not None}
        return TraceContextTextMapPropagator().extract(carrier=str_carrier)
    except Exception:
        return None


def get_tracer(name: str):
    """
    Retorna tracer OpenTelemetry se disponivel, ou None.
    """
    try:
        from opentelemetry import trace

        return trace.get_tracer(name)
    except Exception:
        return None
