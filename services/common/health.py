import os
import socket
from typing import Dict, Any, Tuple
from fastapi import FastAPI
from fastapi.responses import JSONResponse


def _tcp_check(host: str, port: int, timeout: float = 1.5) -> Tuple[bool, str]:
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True, f"{host}:{port} reachable"
    except OSError as exc:
        return False, f"{host}:{port} unreachable ({exc})"


def check_dependencies_ready() -> Tuple[bool, Dict[str, Any]]:
    """
    Verifica conectividade real com PostgreSQL e Redpanda (RNF-05).
    """
    db_host = os.getenv("DB_HOST", "pg-primary")
    db_port = int(os.getenv("DB_PORT", "5432"))
    db_ok, db_detail = _tcp_check(db_host, db_port)

    brokers_raw = os.getenv("KAFKA_BOOTSTRAP_SERVERS", "rp-0:9092,rp-1:9092,rp-2:9092")
    brokers = [b.strip() for b in brokers_raw.split(",") if b.strip()]
    broker_checks = {}
    reachable = 0
    for broker in brokers:
        host, port_str = broker.rsplit(":", 1) if ":" in broker else (broker, "9092")
        ok, detail = _tcp_check(host, int(port_str))
        broker_checks[broker] = {"status": "UP" if ok else "DOWN", "detail": detail}
        if ok:
            reachable += 1

    kafka_ok = reachable >= 1
    all_ok = db_ok and kafka_ok
    return all_ok, {
        "database": {"status": "UP" if db_ok else "DOWN", "detail": db_detail},
        "redpanda": {"status": "UP" if kafka_ok else "DOWN", "reachable": reachable, "brokers": broker_checks},
    }


def register_health_and_version(app: FastAPI, service_name: str) -> None:
    """
    Registra /health/ready real (RNF-05) e /version (RFI-15) no serviço FastAPI.
    """
    @app.get("/version", include_in_schema=False)
    async def service_version():
        return {
            "service": service_name,
            "version": os.getenv("APP_VERSION", "1.0.0"),
            "instance": os.getenv("INSTANCE", os.getenv("NODE_NAME", "local")),
        }

    @app.get("/health/ready")
    async def health_ready():
        ok, checks = check_dependencies_ready()
        payload = {
            "status": "READY" if ok else "NOT_READY",
            "service": service_name,
            "instance": os.getenv("INSTANCE", os.getenv("NODE_NAME", "local")),
            "checks": checks,
        }
        return JSONResponse(status_code=200 if ok else 503, content=payload)
