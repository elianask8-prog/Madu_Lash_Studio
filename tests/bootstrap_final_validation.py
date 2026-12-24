"""Local secure-prompt bootstrap; reuses the installed venv and browser."""
from __future__ import annotations

import getpass
import os
import sys
from pathlib import Path

import reporting


def main() -> int:
    reporting.start([])
    try:
        reporting.stage("verificar ambiente instalado e sintaxe")
        import compileall
        if not compileall.compile_dir(str(Path(__file__).resolve().parent), quiet=1, force=True):
            raise RuntimeError("Compilação Python falhou; nenhum banco foi acessado.")
        import psycopg  # noqa: F401
        from playwright.sync_api import sync_playwright
        reporting.passed("Sintaxe Python e dependências locais")

        browser_root = Path(__file__).resolve().parent / ".playwright-browsers"
        os.environ["PLAYWRIGHT_BROWSERS_PATH"] = str(browser_root)
        with sync_playwright() as playwright:
            if not Path(playwright.chromium.executable_path).is_file():
                raise RuntimeError("Chromium não está presente no diretório local; nenhuma conexão foi aberta.")
        reporting.passed("Chromium já instalado")

        os.environ["MADU_TEST_PROJECT_NAME"] = "madu-agenda-teste"
        os.environ["MADU_TEST_PROJECT_REF"] = input("Project ref de madu-agenda-teste: ").strip()
        os.environ["MADU_TEST_SUPABASE_URL"] = input("URL Supabase de madu-agenda-teste: ").strip()
        os.environ["MADU_TEST_SUPABASE_ANON_KEY"] = input("Chave pública anon/publishable de madu-agenda-teste: ").strip()
        os.environ["MADU_TEST_DB_HOST"] = "db." + os.environ["MADU_TEST_PROJECT_REF"] + ".supabase.co"
        os.environ["MADU_TEST_DB_PORT"] = "5432"
        os.environ["MADU_TEST_DB_NAME"] = "postgres"
        os.environ["MADU_TEST_DB_USER"] = "postgres"
        os.environ["MADU_TEST_AUTOMATION_AUTHORIZED"] = "I_CONFIRM_MADU_AGENDA_TEST_ONLY"

        from automation_common import target_from_env
        target = target_from_env()  # Validate project ref/URL/key shape before asking for passwords.
        email = input("E-mail da conta administradora exclusiva de teste: ").strip()
        db_password = getpass.getpass("Senha PostgreSQL de madu-agenda-teste (oculta): ")
        auth_password = getpass.getpass("Senha Auth da administradora de teste (oculta): ")
        reporting.add_redactions([target.anon_key, target.project_ref, email, db_password, auth_password])
        if not email or not db_password or not auth_password:
            raise RuntimeError("E-mail e senhas de teste são obrigatórios.")
        os.environ["MADU_TEST_ADMIN_EMAIL"] = email
        os.environ["MADU_TEST_DB_PASSWORD"] = db_password
        os.environ["MADU_TEST_ADMIN_PASSWORD"] = auth_password

        from run_final_validation import run
        return run()
    except BaseException as exc:
        reporting.failed("Bootstrap ou rodada final", exc)
        reporting.finish("failed")
        state = getattr(exc, "sqlstate", None)
        suffix = f" SQLSTATE {state}." if state else ""
        print(f"REPROVADO: {type(exc).__name__}.{suffix} Relatório sanitizado: tests/artifacts/latest-validation.json", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
