"""Single entry point: persistent sanitized report, preflight, concurrency, and UI flows."""
from __future__ import annotations

import os
import socket
import sys

import reporting
from automation_common import (
    TEST_ADMIN_UUID,
    admin_email,
    admin_password,
    cleanup_prior_automation_fixtures,
    connect_db,
    db_password,
    target_from_env,
    validate_database,
)
from run_admin_ui import run as run_admin_ui
from run_block05_concurrency import db_counts, main as run_concurrency


def run() -> int:
    reporting.stage("validar configuração exclusiva de teste")
    target = target_from_env()
    password = db_password()
    email = admin_email()
    ui_password = admin_password()
    reporting.add_redactions([target.anon_key, password, email, ui_password, target.project_ref])
    os.environ["MADU_TEST_DB_PASSWORD"] = password
    os.environ["MADU_TEST_ADMIN_EMAIL"] = email
    os.environ["MADU_TEST_ADMIN_PASSWORD"] = ui_password

    with socket.socket() as probe:
        try:
            probe.bind(("127.0.0.1", 8765))
        except OSError as exc:
            raise RuntimeError("Porta 8765 ocupada; nenhum teste foi iniciado e nenhum processo será encerrado.") from exc
    reporting.passed("Porta local 127.0.0.1:8765 disponível")

    reporting.stage("preflight e recuperação de resíduos")
    conn = connect_db(target, password)
    try:
        validate_database(conn, target)
        reporting.passed("Identidade do projeto, role, admin de teste, migração 002 e RLS")
        recovered = cleanup_prior_automation_fixtures(conn, target)
        reporting.passed("Resíduos da automação anterior verificados e limpeza exata concluída", str(recovered))
        baseline = db_counts(conn)
        if baseline["contexts"] != 0:
            raise RuntimeError("Contexto financeiro residual após limpeza exata; rodada interrompida.")
        reporting.passed("Preflight: baseline após recuperação", str(baseline))
    finally:
        conn.close()

    reporting.stage("suíte concorrência PostgreSQL")
    if run_concurrency() != 0:
        raise RuntimeError("Suíte de concorrência retornou código diferente de zero.")

    reporting.stage("suíte interface privada Playwright")
    if run_admin_ui() != 0:
        raise RuntimeError("Suíte da interface retornou código diferente de zero.")
    if reporting.has_failure():
        raise RuntimeError("Uma etapa ou limpeza foi registrada como falha no relatório da rodada.")

    reporting.finish("passed", {"target": "madu-agenda-teste", "baseline_after_cleanup": baseline})
    print("APROVADO: concorrência, interface, limpeza e baseline concluídos. Relatório: tests/artifacts/latest-validation.json")
    return 0


def main() -> int:
    reporting.start([
        os.getenv("MADU_TEST_SUPABASE_ANON_KEY", ""),
        os.getenv("MADU_TEST_DB_PASSWORD", ""),
        os.getenv("MADU_TEST_ADMIN_PASSWORD", ""),
        os.getenv("MADU_TEST_ADMIN_EMAIL", ""),
        os.getenv("MADU_TEST_PROJECT_REF", ""),
    ])
    try:
        return run()
    except BaseException as exc:
        reporting.failed("Execução interrompida", exc)
        reporting.finish("failed")
        state = getattr(exc, "sqlstate", None)
        suffix = f" SQLSTATE {state}." if state else ""
        print(f"REPROVADO: {type(exc).__name__}.{suffix} Relatório sanitizado: tests/artifacts/latest-validation.json", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
