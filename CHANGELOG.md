# Changelog

Todas as mudanças notáveis neste projeto serão documentadas aqui.

Formato baseado em [Keep a Changelog](https://keepachangelog.com/pt-BR/1.0.0/),
versionamento segue [Semantic Versioning](https://semver.org/lang/pt-BR/).

## [Unreleased]

## [0.1.0] — 2026-05-12

### Added
- Dockerfile do PostgreSQL 16 Alpine com PostGIS 3.4 e pgBackRest
- `postgresql.conf` otimizado para 32 GB RAM / 8 vCPU com SSD
- `pg_hba.conf` restritivo: apenas redes Docker internas via SCRAM-SHA-256
- Docker Compose para PostgreSQL, PgBouncer, pgBackRest e postgres_exporter
- Scripts de inicialização SQL: extensões, roles, databases e auditoria LGPD
- pgbackrest.conf com suporte a dois repositórios S3-compatible (R2 + B2)
- Cron de backup: full semanal, differential diário, incremental a cada 6h
- PgBouncer em modo `transaction` com max_client_conn=1000
- postgres_exporter com queries customizadas para PostGIS e pg_stat_statements
- Alertas Prometheus: disco, conexões, backup desatualizado, slow queries
- Dashboard Grafana: TPS, latência, conexões, cache hit ratio, slow queries
- Scripts operacionais: backup, restore, verify, rotate-credentials, healthcheck
- Documentação completa: ARCHITECTURE, BACKUP_RECOVERY, SECURITY, LGPD, ONBOARDING, RUNBOOK
- GitHub Actions: lint (shellcheck, hadolint, yamllint) e validate (docker-compose)

[Unreleased]: https://github.com/seu-usuario/postgres-infra/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/seu-usuario/postgres-infra/releases/tag/v0.1.0
