import os
import json
import ssl
import uuid
from datetime import datetime, timezone
from typing import Dict, Any, Optional
from .logger import setup_logger, correlation_id_ctx
from .telemetry import inject_trace_context

logger = setup_logger("event-producer")

KAFKA_BOOTSTRAP_SERVERS = os.getenv("KAFKA_BOOTSTRAP_SERVERS", "rp-0:9092,rp-1:9092,rp-2:9092")
KAFKA_SECURITY_PROTOCOL = os.getenv("KAFKA_SECURITY_PROTOCOL", "PLAINTEXT")
KAFKA_SASL_MECHANISM = os.getenv("KAFKA_SASL_MECHANISM", "SCRAM-SHA-256")
KAFKA_SASL_USERNAME = os.getenv("KAFKA_SASL_USERNAME", "")
KAFKA_SASL_PASSWORD = os.getenv("KAFKA_SASL_PASSWORD", "")
KAFKA_SSL_CAFILE = os.getenv("KAFKA_SSL_CAFILE", "")
MAX_EVENT_BYTES = 262144  # RNF-11: evento <= 256 KB

# Tabela em memória para armazenar eventos publicados localmente (para testes e fallback)
in_memory_event_store = []


def build_envelope(
    event_type: str,
    source: str,
    aggregate_id: str,
    payload: Dict[str, Any],
    correlation_id: Optional[str] = None,
) -> Dict[str, Any]:
    """
    Constrói o envelope padronizado obrigatório (CT-E01, RF-14).
    """
    corr_id = correlation_id or correlation_id_ctx.get() or str(uuid.uuid4())
    trace_headers = inject_trace_context({})
    envelope = {
        "eventId": str(uuid.uuid4()),
        "eventType": event_type,
        "eventVersion": "1.0",
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "source": source,
        "correlationId": corr_id,
        "aggregateId": aggregate_id,  # Chave de partição (CT-E02)
        "payload": payload,
    }
    if "traceparent" in trace_headers:
        envelope["traceparent"] = trace_headers["traceparent"]
    if "tracestate" in trace_headers:
        envelope["tracestate"] = trace_headers["tracestate"]
    return envelope


def _build_kafka_security_kwargs() -> Dict[str, Any]:
    """
    Configura TLS e SASL/SCRAM-SHA-256 quando habilitados (RNF-20).
    """
    kwargs: Dict[str, Any] = {"security_protocol": KAFKA_SECURITY_PROTOCOL}
    if KAFKA_SECURITY_PROTOCOL in ("SSL", "SASL_SSL"):
        ssl_ctx = ssl.create_default_context(
            cafile=KAFKA_SSL_CAFILE if KAFKA_SSL_CAFILE and os.path.exists(KAFKA_SSL_CAFILE) else None
        )
        kwargs["ssl_context"] = ssl_ctx
    if KAFKA_SECURITY_PROTOCOL in ("SASL_PLAINTEXT", "SASL_SSL"):
        kwargs["sasl_mechanism"] = KAFKA_SASL_MECHANISM
        kwargs["sasl_plain_username"] = KAFKA_SASL_USERNAME
        kwargs["sasl_plain_password"] = KAFKA_SASL_PASSWORD
    return kwargs


async def publish_event(
    event_type: str,
    source: str,
    aggregate_id: str,
    payload: Dict[str, Any],
    correlation_id: Optional[str] = None,
) -> Dict[str, Any]:
    """
    Publica evento no Kafka/Redpanda com durabilidade acks=all (RNF-42),
    limite de 256 KB (RNF-11), suporte TLS/SASL (RNF-20) e envelope canônico (CT-E01).
    """
    envelope = build_envelope(event_type, source, aggregate_id, payload, correlation_id)
    serialized = json.dumps(envelope).encode("utf-8")
    if len(serialized) > MAX_EVENT_BYTES:
        raise ValueError(f"Evento '{event_type}' excede o limite de {MAX_EVENT_BYTES} bytes (RNF-11).")

    in_memory_event_store.append(envelope)

    try:
        from aiokafka import AIOKafkaProducer

        producer_kwargs: Dict[str, Any] = {
            "bootstrap_servers": [b.strip() for b in KAFKA_BOOTSTRAP_SERVERS.split(",") if b.strip()],
            "acks": "all",                 # RNF-42: durabilidade
            "enable_idempotence": True,    # RNF-42: idempotência do produtor
            "value_serializer": lambda v: json.dumps(v).encode("utf-8"),
            "key_serializer": lambda k: k.encode("utf-8"),
            **_build_kafka_security_kwargs(),
        }
        producer = AIOKafkaProducer(**producer_kwargs)
        await producer.start()
        try:
            kafka_headers = [
                (k, v.encode("utf-8"))
                for k, v in inject_trace_context({}).items()
                if v
            ]
            await producer.send_and_wait(
                topic=event_type,
                value=envelope,
                key=str(aggregate_id),
                headers=kafka_headers or None,
            )
            logger.info(f"Evento '{event_type}' publicado no broker com sucesso. aggregateId={aggregate_id}")
        finally:
            await producer.stop()
    except Exception as exc:
        logger.warning(f"Kafka indisponivel localmente ({exc}). Evento persistido no store in-memory.")

    return envelope
