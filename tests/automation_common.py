"""Helpers for explicitly scoped automation against madu-agenda-teste only."""
from __future__ import annotations

import getpass
import json
import os
import re
import uuid
from dataclasses import dataclass
from datetime import date
from pathlib import Path
from typing import Iterable
from urllib.parse import urlsplit

import psycopg

TEST_ADMIN_UUID = "6d145fcc-6bd8-46b4-a8b6-aed69a925494"
PROJECT_NAME = "madu-agenda-teste"


@dataclass(frozen=True)
class Target:
    project_ref: str
    supabase_url: str
    anon_key: str
    db_host: str
    db_port: int
    db_name: str
    db_user: str


def target_from_env() -> Target:
    if os.getenv("MADU_TEST_AUTOMATION_AUTHORIZED") != "I_CONFIRM_MADU_AGENDA_TEST_ONLY":
        raise RuntimeError("Defina a autorização local MADU_TEST_AUTOMATION_AUTHORIZED para o projeto de teste.")
    if os.getenv("MADU_TEST_PROJECT_NAME") != PROJECT_NAME:
        raise RuntimeError("MADU_TEST_PROJECT_NAME precisa ser exatamente madu-agenda-teste.")
    ref = os.getenv("MADU_TEST_PROJECT_REF", "").strip()
    url = os.getenv("MADU_TEST_SUPABASE_URL", "").strip().rstrip("/")
    key = os.getenv("MADU_TEST_SUPABASE_ANON_KEY", "").strip()
    host = os.getenv("MADU_TEST_DB_HOST", "").strip().lower()
    if not re.fullmatch(r"[a-z0-9]{20}", ref):
        raise RuntimeError("Informe MADU_TEST_PROJECT_REF conforme o Dashboard do projeto de teste.")
    parsed = urlsplit(url)
    if parsed.scheme != "https" or parsed.hostname != f"{ref}.supabase.co" or parsed.path or parsed.query or parsed.fragment:
        raise RuntimeError("A URL Supabase não corresponde ao project ref de teste informado.")
    if host != f"db.{ref}.supabase.co":
        raise RuntimeError("O host PostgreSQL não corresponde ao project ref de teste.")
    if not (key.startswith("sb_publishable_") or re.fullmatch(r"eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+", key)):
        raise RuntimeError("A chave Supabase deve ser somente a chave pública anon/publishable do projeto de teste.")
    return Target(
        project_ref=ref,
        supabase_url=url,
        anon_key=key,
        db_host=host,
        db_port=int(os.getenv("MADU_TEST_DB_PORT", "5432")),
        db_name=os.getenv("MADU_TEST_DB_NAME", "postgres"),
        db_user=os.getenv("MADU_TEST_DB_USER", "postgres"),
    )


def admin_email() -> str:
    value = os.getenv("MADU_TEST_ADMIN_EMAIL", "").strip()
    if not value:
        value = input("E-mail da conta administradora exclusiva de teste: ").strip()
    if not value or len(value) > 254:
        raise RuntimeError("E-mail de teste inválido.")
    return value


def admin_password() -> str:
    value = os.getenv("MADU_TEST_ADMIN_PASSWORD")
    if not value:
        value = getpass.getpass("Senha da conta administradora exclusiva de teste (entrada oculta): ")
    if not value:
        raise RuntimeError("A senha da conta de teste não pode ficar vazia.")
    return value


def db_password() -> str:
    value = os.getenv("MADU_TEST_DB_PASSWORD")
    if not value:
        value = getpass.getpass("Senha PostgreSQL do projeto de teste (entrada oculta): ")
    if not value:
        raise RuntimeError("A senha PostgreSQL não pode ficar vazia.")
    return value


def connect_db(target: Target | None = None, password: str | None = None,
               application_name: str = "madu-agenda-test-automation") -> psycopg.Connection:
    target = target or target_from_env()
    password = password if password is not None else db_password()
    return psycopg.connect(
        host=target.db_host,
        port=target.db_port,
        dbname=target.db_name,
        user=target.db_user,
        password=password,
        sslmode="require",
        connect_timeout=12,
        application_name=application_name,
    )


def validate_database(conn: psycopg.Connection, target: Target) -> None:
    with conn.cursor() as cur:
        cur.execute("""
            select current_database(), current_user,
                   exists(select 1 from pg_roles where rolname=current_user and rolsuper),
                   exists(select 1 from private.admin_allowlist where user_id=%s::uuid),
                   exists(select 1 from information_schema.columns
                          where table_schema='public' and table_name='appointment_payments'
                            and column_name='received_at_is_estimated'),
                   coalesce((select relrowsecurity from pg_class where oid='private.agenda_financial_context'::regclass), false)
        """, (TEST_ADMIN_UUID,))
        database, user, is_superuser, is_test_admin, has_correction, context_rls = cur.fetchone()
    if database != target.db_name or user != target.db_user or not is_superuser:
        raise RuntimeError("Conexão recusada: role/database não atendem ao executor isolado (esperado postgres com privilégio de teste).")
    if not is_test_admin or not has_correction or not context_rls:
        raise RuntimeError("Identidade/schema recusados: admin de teste, correção 002 ou RLS do contexto ausentes.")


def set_admin_claims(cur: psycopg.Cursor) -> None:
    cur.execute("set local role authenticated")
    cur.execute("select set_config('request.jwt.claim.sub', %s, true)", (TEST_ADMIN_UUID,))
    cur.execute("select set_config('request.jwt.claims', %s, true)",
                ('{"sub":"' + TEST_ADMIN_UUID + '","role":"authenticated"}',))


def new_run_id() -> str:
    return uuid.uuid4().hex[:12]


def manifest_path() -> Path:
    return Path(__file__).resolve().parent / "artifacts" / "active-run.json"


def safe_cleanup(conn: psycopg.Connection, entry_ids: Iterable[str], client_ids: Iterable[str],
                 procedure_ids: Iterable[str], closing_dates: Iterable[str], template_ids: Iterable[str] = (),
                 settings_snapshot: tuple[str, str] | None = None) -> None:
    entries = [str(uuid.UUID(v)) for v in entry_ids]
    clients = [str(uuid.UUID(v)) for v in client_ids]
    procedures = [str(uuid.UUID(v)) for v in procedure_ids]
    dates = [date.fromisoformat(v) if isinstance(v, str) else v for v in closing_dates]
    templates = list(template_ids)
    if not any((entries, clients, procedures, dates, templates, settings_snapshot)):
        return
    with conn.transaction():
        with conn.cursor() as cur:
            cur.execute("lock table public.appointment_payments, public.appointment_payment_batches, public.calendar_entries, public.daily_closings, public.clients, public.procedures, public.message_templates in access exclusive mode")
            cur.execute("set local session_replication_role = replica")
            if entries:
                cur.execute("delete from public.appointment_payments where entry_id = any(%s::uuid[])", (entries,))
                cur.execute("delete from public.appointment_payment_batches where entry_id = any(%s::uuid[])", (entries,))
                cur.execute("delete from public.calendar_entries where id = any(%s::uuid[])", (entries,))
            if dates:
                cur.execute("delete from public.daily_closings where closing_date = any(%s::date[]) and closed_by = %s::uuid and not closed_by_system",
                            (dates, TEST_ADMIN_UUID))
            if templates:
                cur.execute("delete from public.message_templates where id = any(%s::text[])", (templates,))
            if clients:
                cur.execute("delete from public.clients where id = any(%s::uuid[])", (clients,))
            if procedures:
                cur.execute("delete from public.procedures where id = any(%s::uuid[])", (procedures,))
            if settings_snapshot is not None:
                cur.execute("update public.agenda_settings set closing_time=%s::time, establishment_name=%s where id=true",
                            settings_snapshot)


def cleanup_prior_automation_fixtures(conn: psycopg.Connection, target: Target) -> dict[str, int]:
    """Recover only recorded or explicitly marked fixtures from this automation."""
    path = manifest_path()
    if path.exists():
        manifest = json.loads(path.read_text(encoding="utf-8"))
        if manifest.get("project_ref") != target.project_ref:
            raise RuntimeError("Manifesto pendente pertence a outro projeto; limpeza recusada.")
        if "entry_ids" in manifest:
            safe_cleanup(conn, manifest.get("entry_ids", []), manifest.get("client_ids", []),
                         manifest.get("procedure_ids", []), manifest.get("closing_dates", []),
                         manifest.get("template_ids", []))
        else:
            with conn.cursor() as cur:
                cur.execute("select id from public.clients where name=%s", (manifest["client_name"],))
                clients = [str(row[0]) for row in cur.fetchall()]
                cur.execute("select id from public.procedures where name=%s", (manifest["procedure_name"],))
                procedures = [str(row[0]) for row in cur.fetchall()]
                cur.execute("select id from public.calendar_entries where client_id=any(%s::uuid[])", (clients,))
                entries = [str(row[0]) for row in cur.fetchall()]
                cur.execute("select id from public.message_templates where label=%s", (manifest["template_label"],))
                templates = [str(row[0]) for row in cur.fetchall()]
            safe_cleanup(conn, entries, clients, procedures, [manifest["closing_date"]], templates)
        conn.commit()
        path.unlink()

    with conn.cursor() as cur:
        cur.execute("select id from public.clients where name like 'TESTE UI % CLIENTE' or name like 'TESTE CONCORRÊNCIA %'")
        clients = [str(row[0]) for row in cur.fetchall()]
        cur.execute("select id from public.procedures where name like 'TESTE UI % PROCEDIMENTO' or name like 'TESTE CONCORRÊNCIA %'")
        procedures = [str(row[0]) for row in cur.fetchall()]
        cur.execute("select id from public.calendar_entries where client_id=any(%s::uuid[])", (clients,))
        entries = [str(row[0]) for row in cur.fetchall()]
        cur.execute("select distinct (starts_at at time zone 'America/Sao_Paulo')::date from public.calendar_entries where id=any(%s::uuid[])", (entries,))
        dates = [row[0] for row in cur.fetchall()]
        cur.execute("select id from public.message_templates where label like 'TESTE UI % MODELO'")
        templates = [str(row[0]) for row in cur.fetchall()]

    found = {"clients": len(clients), "procedures": len(procedures),
             "entries": len(entries), "templates": len(templates), "closing_dates": len(dates)}
    if any(found.values()):
        safe_cleanup(conn, entries, clients, procedures, dates, templates)
        conn.commit()
    return found
