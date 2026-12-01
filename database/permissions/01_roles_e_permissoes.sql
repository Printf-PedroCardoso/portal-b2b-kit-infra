-- Permissões dos microserviços do Portal B2B
-- Banco: portal_b2b
-- Schema: public
-- PostgreSQL 17.6

BEGIN;

GRANT CONNECT ON DATABASE portal_b2b TO
    svc_usuarios,
    svc_produtos,
    svc_fornecimentos,
    svc_demanda,
    svc_mercado,
    svc_negociacao,
    svc_pedidos,
    svc_logistica,
    svc_transportadoras;

GRANT USAGE ON SCHEMA public TO
    svc_usuarios,
    svc_produtos,
    svc_fornecimentos,
    svc_demanda,
    svc_mercado,
    svc_negociacao,
    svc_pedidos,
    svc_logistica,
    svc_transportadoras;

GRANT SELECT, INSERT, UPDATE, DELETE
ON ALL TABLES IN SCHEMA public
TO
    svc_usuarios,
    svc_produtos,
    svc_fornecimentos,
    svc_demanda,
    svc_mercado,
    svc_negociacao,
    svc_pedidos,
    svc_logistica,
    svc_transportadoras;

GRANT USAGE, SELECT
ON ALL SEQUENCES IN SCHEMA public
TO
    svc_usuarios,
    svc_produtos,
    svc_fornecimentos,
    svc_demanda,
    svc_mercado,
    svc_negociacao,
    svc_pedidos,
    svc_logistica,
    svc_transportadoras;

-- Permissões automáticas para novos objetos criados por portal_admin
ALTER DEFAULT PRIVILEGES FOR ROLE portal_admin IN SCHEMA public
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO
    svc_usuarios,
    svc_produtos,
    svc_fornecimentos,
    svc_demanda,
    svc_mercado,
    svc_negociacao,
    svc_pedidos,
    svc_logistica,
    svc_transportadoras;

ALTER DEFAULT PRIVILEGES FOR ROLE portal_admin IN SCHEMA public
GRANT USAGE, SELECT ON SEQUENCES TO
    svc_usuarios,
    svc_produtos,
    svc_fornecimentos,
    svc_demanda,
    svc_mercado,
    svc_negociacao,
    svc_pedidos,
    svc_logistica,
    svc_transportadoras;

COMMIT;