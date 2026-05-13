# Migrations de Schema

## Responsabilidade das aplicações

As migrations de schema das tabelas de negócio **não são responsabilidade deste repositório**.

Cada aplicação gerencia suas próprias migrations com a ferramenta de sua preferência:

| Aplicação   | Banco           | Ferramenta | Localização                      |
|-------------|-----------------|------------|----------------------------------|
| API GraphQL | `api_db`        | Flyway     | `api-service/src/main/resources/db/migration/` |
| Authentik   | `authentik_db`  | interno    | gerenciado pelo Authentik        |
| GlitchTip   | `glitchtip_db`  | interno    | gerenciado pelo GlitchTip        |
| Metabase    | `metabase_db`   | interno    | gerenciado pelo Metabase         |

## O que este repositório provisiona

Este repositório cria apenas a **infraestrutura base** do banco:

1. **`init/00_extensions.sql`** — Extensões PostgreSQL (PostGIS, pg_stat_statements, etc.)
2. **`init/10_roles.sh`** — Roles com menor privilégio por aplicação
3. **`init/20_databases.sh`** — Databases e permissões iniciais
4. **`init/30_audit.sql`** — Infraestrutura de auditoria LGPD (schema, triggers, funções)

Esses scripts rodam **uma única vez**, quando o volume de dados do Postgres está vazio.
Se precisar re-executar algum deles, eles são idempotentes (`IF NOT EXISTS`, `ON CONFLICT DO NOTHING`).

## Convenção para migrations da API

No projeto `api-service` (Spring Boot), o Flyway deve seguir:

```
src/main/resources/db/migration/
├── V1__create_monuments_table.sql
├── V2__add_geospatial_index.sql
├── V3__create_users_table.sql        ← adiciona trigger de auditoria ao final
└── V4__add_audit_trigger_users.sql   ← CREATE TRIGGER audit_users ...
```

**Importante**: ao criar tabelas com dados pessoais, adicionar o trigger de auditoria:

```sql
-- Ao final da migration de cada tabela com dados pessoais:
CREATE TRIGGER audit_<tablename>
    AFTER INSERT OR UPDATE OR DELETE ON public.<tablename>
    FOR EACH ROW EXECUTE FUNCTION audit.log_changes();
```

## Referências

- [Flyway — Documentação](https://flywaydb.org/documentation/)
- [PostgreSQL — Arquitetura de Migrations](https://www.postgresql.org/docs/current/index.html)
- `docs/LGPD.md` — como adicionar auditoria a novas tabelas
