\set ON_ERROR_STOP on

\i /opt/bdsd/00_criar_banco.sql

\connect portal_b2b

\i /opt/bdsd/01_estrutura.sql
\i /opt/bdsd/02_carga_perfis.sql

\i /opt/permissions/00_criar_roles.sql
\i /opt/permissions/01_roles_e_permissoes.sql
