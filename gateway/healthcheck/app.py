#!/usr/bin/env python3
"""
Agregador de Health Check Profundo do Gateway (RNF-05, INF-03, RFI-03, RNF-02, RFI-15).

Endpoints:
  - GET /health           -> {"status": "UP"} (200)
  - GET /health/live      -> {"status": "UP"} (200)
  - GET /version          -> {"version": "...", "node": "..."} (200)
  - GET /health/ready     -> Verifica PostgreSQL, Redpanda e os 9 serviços configurados.
                             Retorna 200 se todos estiverem saudáveis ou 503 se houver falha.
  - GET /health/ready/app1 e /health/ready/app2 -> Prontidão isolada por instância (PoC local).
"""

import concurrent.futures
import json
import os
import socket
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Dict, List, Tuple

PORT = int(os.getenv("HEALTH_AGGREGATOR_PORT", "8089"))
NODE_NAME = os.getenv("NODE_NAME", os.getenv("HOSTNAME", "gateway"))
APP_VERSION = os.getenv("APP_VERSION", "1.0.0")
PROBE_TIMEOUT = float(os.getenv("HEALTH_PROBE_TIMEOUT_SECONDS", "2.0"))
DB_HOST = os.getenv("DB_HOST", "pg-primary")
DB_PORT = int(os.getenv("DB_PORT", "5432"))
KAFKA_BROKERS = os.getenv("KAFKA_BOOTSTRAP_SERVERS", "rp-0:9092,rp-1:9092,rp-2:9092")
HEALTH_MODE = os.getenv("HEALTH_MODE", "single")  # "single" (AWS EC2) ou "active-active" (PoC local)
HEALTH_STRICT_MODE = os.getenv("HEALTH_STRICT_MODE", "true").lower() == "true"
# Por seguranca, /health/ready publico nao expoe RDS/IPs privados/portas internas nem aceita ?full=true
HEALTH_EXPOSE_DETAILS = os.getenv("HEALTH_EXPOSE_DETAILS", "false").lower() == "true"
HEALTH_ALLOW_FULL_QUERY = os.getenv("HEALTH_ALLOW_FULL_QUERY", "false").lower() == "true"

DEFAULT_SERVICES_SINGLE = (
    "usuarios-service:8101,"
    "produtos-service:8102,"
    "fornecimentos-service:8103,"
    "demanda-service:8104,"
    "mercado-service:8105,"
    "negociacao-service:8106,"
    "pedidos-service:8107,"
    "logistica-service:8108,"
    "transportadoras-service:8109"
)

DEFAULT_SERVICES_PAIRS = (
    "usuarios:app1-usuarios:8101|app2-usuarios:8101,"
    "produtos:app1-produtos:8102|app2-produtos:8102,"
    "fornecimentos:app1-fornecimentos:8103|app2-fornecimentos:8103,"
    "demanda:app1-demanda:8104|app2-demanda:8104,"
    "mercado:app1-mercado:8105|app2-mercado:8105,"
    "negociacao:app1-negociacao:8106|app2-negociacao:8106,"
    "pedidos:app1-pedidos:8107|app2-pedidos:8107,"
    "logistica:app1-logistica:8108|app2-logistica:8108,"
    "transportadoras:app1-transportadoras:8109|app2-transportadoras:8109"
)

SERVICES_SPEC = os.getenv(
    "HEALTH_SERVICES",
    DEFAULT_SERVICES_PAIRS if HEALTH_MODE == "active-active" else DEFAULT_SERVICES_SINGLE,
)


def check_tcp(host: str, port: int, timeout: float = PROBE_TIMEOUT) -> Tuple[bool, str]:
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True, f"{host}:{port} reachable"
    except OSError as exc:
        return False, f"{host}:{port} unreachable ({exc})"


def check_http_ready(target: str, path: str = "/health/ready", timeout: float = PROBE_TIMEOUT) -> Tuple[bool, str]:
    url = f"http://{target}{path}"
    req = urllib.request.Request(url, method="GET")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            if 200 <= resp.status < 300:
                return True, f"{target} HTTP {resp.status}"
            return False, f"{target} HTTP {resp.status}"
    except urllib.error.HTTPError as exc:
        return False, f"{target} HTTP {exc.code}"
    except Exception as exc:
        return False, f"{target} error ({exc})"


def check_database() -> Dict[str, Any]:
    ok, detail = check_tcp(DB_HOST, DB_PORT)
    return {"status": "UP" if ok else "DOWN", "detail": detail}


def check_kafka() -> Dict[str, Any]:
    brokers = [b.strip() for b in KAFKA_BROKERS.split(",") if b.strip()]
    results = {}
    reachable = 0
    for broker in brokers:
        if ":" in broker:
            host, port_str = broker.rsplit(":", 1)
            port = int(port_str)
        else:
            host, port = broker, 9092
        ok, detail = check_tcp(host, port)
        results[broker] = {"status": "UP" if ok else "DOWN", "detail": detail}
        if ok:
            reachable += 1

    # Com 3 brokers (quórum Raft), exige maioria (>= 2) quando há 3 configurados; com 1 broker exige >= 1
    min_required = 2 if len(brokers) >= 3 else 1
    cluster_ok = reachable >= min_required
    return {
        "status": "UP" if cluster_ok else "DOWN",
        "reachable": reachable,
        "total": len(brokers),
        "min_required": min_required,
        "brokers": results,
    }


def check_services_single(spec: str) -> Tuple[bool, Dict[str, Any]]:
    targets = [t.strip() for t in spec.split(",") if t.strip()]
    details: Dict[str, Any] = {}
    all_ok = True

    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, len(targets))) as pool:
        future_map = {pool.submit(check_http_ready, target): target for target in targets}
        for future in concurrent.futures.as_completed(future_map):
            target = future_map[future]
            ok, detail = future.result()
            details[target] = {"status": "UP" if ok else "DOWN", "detail": detail}
            if not ok:
                all_ok = False

    return all_ok, details


def check_services_active_active(spec: str, instance_filter: str = "") -> Tuple[bool, Dict[str, Any]]:
    entries = [e.strip() for e in spec.split(",") if e.strip()]
    details: Dict[str, Any] = {}
    all_ok = True

    expected_services: List[str] = []
    tasks = []
    for entry in entries:
        svc_name, targets_str = entry.split(":", 1)
        expected_services.append(svc_name)
        targets = [t.strip() for t in targets_str.split("|") if t.strip()]
        if instance_filter:
            targets = [t for t in targets if t.startswith(f"{instance_filter}-")]
        for target in targets:
            tasks.append((svc_name, target))

    if not expected_services or not tasks:
        detail = (
            f"Nenhum serviço configurado para a instância '{instance_filter}'"
            if instance_filter
            else "Nenhum serviço configurado em HEALTH_SERVICES"
        )
        return False, {"_config": {"status": "DOWN", "detail": detail}}

    results_by_svc: Dict[str, Dict[str, Any]] = {svc: {} for svc in expected_services}
    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, len(tasks))) as pool:
        future_map = {pool.submit(check_http_ready, target): (svc, target) for svc, target in tasks}
        for future in concurrent.futures.as_completed(future_map):
            svc, target = future_map[future]
            ok, detail = future.result()
            results_by_svc[svc][target] = {"status": "UP" if ok else "DOWN", "detail": detail}

    for svc, replicas in results_by_svc.items():
        if not replicas:
            svc_ok = False
        elif instance_filter:
            svc_ok = all(r["status"] == "UP" for r in replicas.values())
        else:
            # Em modo ativo-ativo no gateway unificado local, basta >= 1 instância saudável por serviço
            svc_ok = any(r["status"] == "UP" for r in replicas.values())
        details[svc] = {"status": "UP" if svc_ok else "DOWN", "replicas": replicas}
        if not svc_ok:
            all_ok = False

    return all_ok, details


def run_readiness(
    instance_filter: str = "",
    force_full: bool = False,
    include_details: bool = False,
) -> Tuple[int, Dict[str, Any]]:
    started = time.perf_counter()
    check_svcs = HEALTH_STRICT_MODE or force_full or bool(instance_filter)

    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
        f_db = pool.submit(check_database)
        f_kafka = pool.submit(check_kafka)
        f_svcs = None
        if check_svcs:
            if HEALTH_MODE == "active-active":
                f_svcs = pool.submit(check_services_active_active, SERVICES_SPEC, instance_filter)
            else:
                f_svcs = pool.submit(check_services_single, SERVICES_SPEC)

        db_res = f_db.result()
        kafka_res = f_kafka.result()
        if f_svcs is not None:
            svcs_ok, svcs_res = f_svcs.result()
        else:
            svcs_ok, svcs_res = True, {"skipped": "HEALTH_STRICT_MODE=false"}

    db_ok = db_res["status"] == "UP"
    kafka_ok = kafka_res["status"] == "UP"

    if check_svcs:
        ready = db_ok and kafka_ok and svcs_ok
    else:
        # Modo de transição opcional em integracao: valida RDS + Redpanda sem spam nos serviços
        ready = db_ok and kafka_ok

    if not include_details:
        # Payload público sanitizado: sem hostnames RDS, IPs privados da VPC ou portas internas
        payload: Dict[str, Any] = {
            "status": "READY" if ready else "NOT_READY",
            "checks": {
                "database": "UP" if db_ok else "DOWN",
                "redpanda": "UP" if kafka_ok else "DOWN",
                "services": ("UP" if svcs_ok else "DOWN") if check_svcs else "SKIPPED",
            },
        }
        return (200 if ready else 503), payload

    payload = {
        "status": "READY" if ready else "NOT_READY",
        "node": instance_filter or NODE_NAME,
        "version": APP_VERSION,
        "strict": HEALTH_STRICT_MODE,
        "latencyMs": round((time.perf_counter() - started) * 1000, 2),
        "checks": {
            "database": db_res,
            "redpanda": kafka_res,
            "services": svcs_res,
        },
    }
    return (200 if ready else 503), payload


class HealthHandler(BaseHTTPRequestHandler):
    def _send_json(self, status_code: int, body: Dict[str, Any]) -> None:
        raw = json.dumps(body, ensure_ascii=False).encode("utf-8")
        self.send_response(status_code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("X-Served-By", NODE_NAME)
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self) -> None:
        parts = self.path.split("?", 1)
        path = parts[0]
        query = parts[1] if len(parts) > 1 else ""
        internal_details = self.headers.get("X-Health-Details") == "1"
        include_details = HEALTH_EXPOSE_DETAILS or internal_details
        force_full = ("full=true" in query) and (HEALTH_ALLOW_FULL_QUERY or internal_details)
        if path in ("/health", "/health/live"):
            self._send_json(200, {"status": "UP", "node": NODE_NAME})
        elif path == "/version":
            self._send_json(200, {"service": "portal-b2b-gateway", "version": APP_VERSION, "node": NODE_NAME})
        elif path == "/health/ready":
            code, payload = run_readiness(force_full=force_full, include_details=include_details)
            self._send_json(code, payload)
        elif path.startswith("/health/ready/"):
            inst = path.rsplit("/", 1)[-1].strip()
            code, payload = run_readiness(instance_filter=inst, force_full=True, include_details=include_details)
            self._send_json(code, payload)
        else:
            self._send_json(404, {"status": "NOT_FOUND", "path": path})

    def log_message(self, format: str, *args: Any) -> None:
        # Log JSON mínimo em stdout (SW-07)
        print(
            json.dumps(
                {
                    "timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                    "level": "INFO",
                    "service": "health-aggregator",
                    "node": NODE_NAME,
                    "message": format % args,
                }
            ),
            flush=True,
        )


def main() -> None:
    server = ThreadingHTTPServer(("0.0.0.0", PORT), HealthHandler)
    print(
        json.dumps(
            {
                "timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                "level": "INFO",
                "service": "health-aggregator",
                "node": NODE_NAME,
                "message": f"Listening on 0.0.0.0:{PORT} (mode={HEALTH_MODE}, strict={HEALTH_STRICT_MODE})",
            }
        ),
        flush=True,
    )
    server.serve_forever()


if __name__ == "__main__":
    main()
