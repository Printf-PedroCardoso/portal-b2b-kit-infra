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

-- As migrations das tabelas com RLS (BDSD #25) já concedem os privilégios
-- de cada serviço, inclusive por coluna. Um GRANT geral os ampliaria de novo.
DO $permissoes$
DECLARE
    relacao record;
BEGIN
    FOR relacao IN
        SELECT c.relname FROM pg_catalog.pg_class AS c
        WHERE c.relnamespace = 'public'::regnamespace
          AND c.relkind IN ('r', 'p', 'v', 'm', 'f') AND NOT c.relrowsecurity
    LOOP
        EXECUTE format(
            'GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.%I TO
             svc_usuarios, svc_produtos, svc_fornecimentos, svc_demanda, svc_mercado,
             svc_negociacao, svc_pedidos, svc_logistica, svc_transportadoras',
            relacao.relname
        );
    END LOOP;
END
$permissoes$;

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