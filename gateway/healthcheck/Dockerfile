# ==============================================================================
# Dockerfile do Agregador de Health Check Profundo (RNF-05, SW-01, R12)
# Multi-stage, usuário não-root, versão fixa, sem dependências externas.
# ==============================================================================
FROM python:3.12-slim AS builder
WORKDIR /build
COPY app.py /build/app.py
RUN python3 -m py_compile /build/app.py

FROM python:3.12-slim AS runner
WORKDIR /app

RUN apt-get update && \
    apt-get upgrade -y --no-install-recommends && \
    rm -rf /var/lib/apt/lists/* && \
    groupadd -g 1000 appuser && \
    useradd -u 1000 -g appuser -s /bin/sh -m appuser

COPY --from=builder --chown=appuser:appuser /build/app.py /app/app.py

ENV PYTHONUNBUFFERED=1 \
    HEALTH_AGGREGATOR_PORT=8089

USER appuser

EXPOSE 8089

HEALTHCHECK --interval=10s --timeout=3s --start-period=5s --retries=3 \
  CMD python3 -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8089/health/live', timeout=2)" || exit 1

CMD ["python3", "/app/app.py"]
