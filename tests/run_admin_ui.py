"""Playwright smoke/flow suite for the private admin UI against madu-agenda-teste."""
from __future__ import annotations

import json
import os
import re
import sys
import threading
import uuid
from datetime import date, datetime, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

from playwright.sync_api import TimeoutError as PlaywrightTimeoutError
from playwright.sync_api import sync_playwright

from automation_common import (
    TEST_ADMIN_UUID,
    admin_email,
    admin_password,
    connect_db,
    db_password,
    manifest_path,
    new_run_id,
    safe_cleanup,
    target_from_env,
    validate_database,
)
from serve_admin_test import create_server
from reporting import failed as report_failed, passed as report_passed, stage as report_stage

ZONE = ZoneInfo("America/Sao_Paulo")
BASE_URL = "http://127.0.0.1:8765/admin/"


class ReportedChecks(list):
    def append(self, value):
        super().append(value)
        report_passed("Interface: " + value)


def assert_mobile_layout(page, surface: str, width: int) -> None:
    page.set_viewport_size({"width": width, "height": 844})
    dimensions = page.evaluate("({width:document.documentElement.clientWidth,scroll:document.documentElement.scrollWidth})")
    if dimensions["scroll"] > dimensions["width"] + 2:
        raise AssertionError(f"Layout móvel excedeu a largura em {surface} ({width}px).")


def assert_mobile_dialog(page, dialog_id: str, width: int) -> None:
    rect = page.locator(f"#{dialog_id}").evaluate("el => el.getBoundingClientRect().width")
    available = page.evaluate("document.documentElement.clientWidth")
    if rect > available + 2:
        raise AssertionError(f"Diálogo {dialog_id} excedeu a tela ({width}px).")


def brl(cents: int) -> str:
    value = f"{cents / 100:,.2f}"
    return "R$ " + value.replace(",", "X").replace(".", ",").replace("X", ".")


def choose_empty_day(conn, future: bool) -> date:
    today = datetime.now(ZONE).date()
    offsets = range(2, 30) if future else range(2, 180)
    for offset in offsets:
        candidate = today + timedelta(days=offset) if future else today - timedelta(days=offset)
        with conn.cursor() as cur:
            cur.execute("""
                select not exists(select 1 from public.calendar_entries
                                  where (starts_at at time zone 'America/Sao_Paulo')::date=%s)
                   and not exists(select 1 from public.daily_closings where closing_date=%s)
            """, (candidate, candidate))
            if cur.fetchone()[0]:
                return candidate
    raise RuntimeError("Não há data vazia adequada para a suíte; nenhum fluxo foi iniciado.")


def lookup_ids(conn, client_name: str, procedure_name: str, template_label: str):
    with conn.cursor() as cur:
        cur.execute("select id from public.clients where name=%s", (client_name,))
        client = cur.fetchone()
        cur.execute("select id from public.procedures where name=%s", (procedure_name,))
        procedure = cur.fetchone()
        cur.execute("select id from public.calendar_entries where client_id=%s::uuid", (str(client[0]),)) if client else None
        entries = [str(row[0]) for row in cur.fetchall()] if client else []
        cur.execute("select id from public.message_templates where label=%s", (template_label,))
        templates = [row[0] for row in cur.fetchall()]
    return ([str(client[0])] if client else [], [str(procedure[0])] if procedure else [], entries, templates)


def cleanup_by_marker(conn, client_name: str, procedure_name: str, template_label: str,
                      close_date: date) -> None:
    client_ids, procedure_ids, entries, templates = lookup_ids(conn, client_name, procedure_name, template_label)
    safe_cleanup(conn, entries, client_ids, procedure_ids, [close_date], templates)


def run() -> int:
    report_stage("interface privada e autenticação")
    target = target_from_env()
    password = db_password()
    conn = connect_db(target, password)
    validate_database(conn, target)
    with conn.cursor() as cur:
        cur.execute("select coalesce(sum(amount_cents),0) from public.appointment_payments where not received_at_is_estimated and received_at >= date_trunc('day', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo' and received_at < (date_trunc('day', now() at time zone 'America/Sao_Paulo') + interval '1 day') at time zone 'America/Sao_Paulo'")
        received_today_before = cur.fetchone()[0]
    baseline = {
        "clients": conn.execute("select count(*) from public.clients").fetchone()[0],
        "procedures": conn.execute("select count(*) from public.procedures").fetchone()[0],
        "entries": conn.execute("select count(*) from public.calendar_entries").fetchone()[0],
        "payments": conn.execute("select count(*) from public.appointment_payments").fetchone()[0],
        "closings": conn.execute("select count(*) from public.daily_closings").fetchone()[0],
        "contexts": conn.execute("select count(*) from private.agenda_financial_context").fetchone()[0],
    }
    if baseline["contexts"]:
        conn.close()
        raise RuntimeError("Há contexto financeiro residual; a suíte de interface não iniciou.")

    run_id = new_run_id()
    client_name = f"TESTE UI {run_id} CLIENTE"
    procedure_name = f"TESTE UI {run_id} PROCEDIMENTO"
    template_label = f"TESTE UI {run_id} MODELO"
    future_day = choose_empty_day(conn, True)
    closing_date = choose_empty_day(conn, False)
    email = admin_email()
    ui_password = admin_password()
    server = create_server(target)
    if server.server_address[0] != "127.0.0.1":
        server.server_close()
        conn.close()
        raise RuntimeError("O servidor da interface não está limitado a 127.0.0.1.")
    manifest = manifest_path()
    manifest.parent.mkdir(parents=True, exist_ok=True)
    if manifest.exists():
        server.server_close()
        conn.close()
        raise RuntimeError("Existe manifesto anterior de automação; limpe a execução interrompida antes de continuar.")
    manifest.write_text(json.dumps({
        "project_ref": target.project_ref, "run_id": run_id,
        "client_name": client_name, "procedure_name": procedure_name,
        "template_label": template_label, "closing_date": closing_date.isoformat(),
        "baseline_counts": baseline,
    }, indent=2), encoding="utf-8")

    thread = threading.Thread(target=server.serve_forever, name="madu-test-ui", daemon=True)
    checks: list[str] = ReportedChecks()
    page_errors: list[str] = []
    try:
        thread.start()
        with sync_playwright() as playwright:
            browser = playwright.chromium.launch(headless=True)
            context = browser.new_context(viewport={"width": 1365, "height": 900}, service_workers="allow")
            page = context.new_page()
            page.on("pageerror", lambda error: page_errors.append(type(error).__name__))
            page.route("https://wa.me/**", lambda route: route.abort())
            page.goto(BASE_URL, wait_until="domcontentloaded")
            if page.url != BASE_URL:
                raise AssertionError("O servidor local não usou a origem loopback esperada.")
            page.locator("#email").fill(email)
            page.locator("#password").fill(ui_password)
            page.locator("#login-form button[type=submit]").click()
            page.locator("#app").wait_for(state="visible", timeout=30000)
            checks.append("autenticação da administradora de teste")

            # Validate every private section and its main creation dialogs at narrow widths.
            for width in (390, 320):
                for page_key in ("agenda", "clientes", "procedimentos", "financeiro", "configuracoes"):
                    page.locator(f'[data-page="{page_key}"]').click()
                    page.locator(f"#page-{page_key}").wait_for(state="visible")
                    assert_mobile_layout(page, page_key, width)
                    dialog_map = {
                        "agenda": ("#quick-add", "entry-dialog"),
                        "clientes": ("#new-client", "client-dialog"),
                        "procedimentos": ("#new-procedure", "procedure-dialog"),
                        "configuracoes": ("#new-template", "template-dialog"),
                    }
                    if page_key in dialog_map:
                        opener, dialog_id = dialog_map[page_key]
                        page.locator(opener).click()
                        page.locator(f"#{dialog_id}").wait_for(state="visible")
                        assert_mobile_dialog(page, dialog_id, width)
                        page.locator(f"#{dialog_id} .close-dialog").last.click()
                        page.locator(f"#{dialog_id}").wait_for(state="hidden")
            checks.append("responsividade das cinco áreas privadas e diálogos em 390px/320px")
            page.set_viewport_size({"width": 1365, "height": 900})
            page.locator('[data-page="agenda"]').click()

            # Cadastro de cliente e procedimento fictícios pela própria interface.
            page.locator('[data-page="clientes"]').click()
            page.locator("#new-client").click()
            page.locator('#client-form [name="name"]').fill(client_name)
            page.locator('#client-form [name="phone"]').fill("11999990091")
            page.locator('#client-form button[type="submit"]').click()
            page.get_by_text(client_name, exact=True).wait_for()
            page.locator('[data-page="procedimentos"]').click()
            page.locator("#new-procedure").click()
            page.locator('#procedure-form [name="name"]').fill(procedure_name)
            page.locator('#procedure-form [name="price"]').fill("50.00")
            page.locator('#procedure-form [name="duration"]').fill("60")
            page.locator('#procedure-form button[type="submit"]').click()
            page.get_by_text(procedure_name, exact=True).wait_for()
            checks.append("cadastro de cliente e procedimento")

            client_ids, _, _, _ = lookup_ids(conn, client_name, procedure_name, template_label)
            if len(client_ids) != 1:
                raise AssertionError("A interface não criou a cliente fictícia esperada.")
            client_id = client_ids[0]

            # Um atendimento futuro, um conflito de horário e um cancelamento com motivo.
            page.locator('[data-page="agenda"]').click()
            page.locator("#date-picker").fill(future_day.isoformat())
            page.locator("#date-picker").dispatch_event("change")
            page.locator("#quick-add").click()
            form = page.locator("#entry-form")
            form.locator('[name="client_id"]').select_option(client_id)
            procedure_options = form.locator('[name="procedure_id"] option').all()
            procedure_id = next(o.get_attribute("value") for o in procedure_options if procedure_name in (o.inner_text() or ""))
            form.locator('[name="procedure_id"]').select_option(procedure_id)
            form.locator('[name="date"]').fill(future_day.isoformat())
            form.locator('[name="start"]').fill("10:00")
            form.locator('button[type="submit"]').click()
            page.locator("#entry-dialog").wait_for(state="hidden")
            page.locator(".event-chip").filter(has_text="10:00").wait_for()

            page.locator("#quick-add").click()
            form = page.locator("#entry-form")
            form.locator('[name="client_id"]').select_option(client_id)
            form.locator('[name="procedure_id"]').select_option(procedure_id)
            form.locator('[name="date"]').fill(future_day.isoformat())
            form.locator('[name="start"]').fill("10:30")
            form.locator('button[type="submit"]').click()
            page.get_by_text(re.compile("conflit|horário", re.I)).first.wait_for(timeout=15000)
            page.locator("#entry-dialog .close-dialog").last.click()

            page.locator("#quick-add").click()
            form = page.locator("#entry-form")
            form.locator('[name="client_id"]').select_option(client_id)
            form.locator('[name="procedure_id"]').select_option(procedure_id)
            form.locator('[name="date"]').fill(future_day.isoformat())
            form.locator('[name="start"]').fill("12:00")
            form.locator('button[type="submit"]').click()
            page.locator("#entry-dialog").wait_for(state="hidden")
            page.once("dialog", lambda dialog: dialog.accept())
            page.locator(".event-chip").filter(has_text="12:00").click()
            form = page.locator("#entry-form")
            form.locator('[name="status"]').select_option("cancelled")
            form.locator('[name="cancellation_reason"]').fill("Cancelamento fictício de automação")
            form.locator('button[type="submit"]').click()
            page.locator("#entry-dialog").wait_for(state="hidden")
            checks.append("agendamento, conflito e cancelamento")

            # Conclusão financeira pela interface e pagamento recebido hoje.
            page.locator(".event-chip").filter(has_text="10:00").click()
            form = page.locator("#entry-form")
            form.locator('[name="status"]').select_option("completed")
            form.locator('button[type="submit"]').click()
            page.locator("#completion-dialog").wait_for(state="visible")
            page.set_viewport_size({"width": 390, "height": 844})
            assert_mobile_dialog(page, "completion-dialog", 390)
            page.set_viewport_size({"width": 1365, "height": 900})
            payment = page.locator("#completion-form")
            payment.locator(".payment-part input").fill("50.00")
            payment.locator('button[type="submit"]').click()
            page.locator("#completion-dialog").wait_for(state="hidden")
            appointment_row = conn.execute(
                "select id, (starts_at at time zone 'America/Sao_Paulo')::date from public.calendar_entries where client_id=%s::uuid and (starts_at at time zone 'America/Sao_Paulo')::date=%s and (starts_at at time zone 'America/Sao_Paulo')::time=time '10:00'",
                (client_id, future_day),
            ).fetchone()
            if not appointment_row:
                raise AssertionError("Atendimento criado pela interface não localizado para relatório.")
            entry_id = str(appointment_row[0])
            receipt = conn.execute(
                "select amount_cents, received_at, received_at_is_estimated from public.appointment_payments where entry_id=%s::uuid",
                (entry_id,),
            ).fetchone()
            if not receipt or receipt[0] != 5000 or receipt[2] is not False:
                raise AssertionError("O recebimento da interface não foi gravado com data real.")
            checks.append("conclusão, pagamento e histórico financeiro")

            # Histórico e mensagem permanecem em prévia; nenhuma aba ou envio real ao WhatsApp.
            page.locator('[data-page="clientes"]').click()
            card = page.locator("article.record-card").filter(has_text=client_name)
            card.get_by_role("button", name="Histórico").click()
            page.locator("#client-history table").get_by_text(procedure_name).wait_for()
            card.get_by_role("button", name="WhatsApp").click()
            page.locator("#message-dialog").wait_for(state="visible")
            page.set_viewport_size({"width": 320, "height": 740})
            assert_mobile_dialog(page, "message-dialog", 320)
            if client_name not in page.locator('#message-form [name="preview"]').input_value():
                raise AssertionError("A prévia do modelo não substituiu o nome da cliente.")
            page.locator("#message-dialog .close-dialog").last.click()
            page.set_viewport_size({"width": 1365, "height": 900})
            checks.append("histórico e prévia WhatsApp sem envio")

            # Modelo e configurações são alterados pela interface e restaurados na limpeza final.
            page.locator('[data-page="configuracoes"]').click()
            page.locator("#new-template").click()
            page.locator('#template-form [name="label"]').fill(template_label)
            page.locator('#template-form [name="body"]').fill("Olá {{nome}}, teste {{data}}")
            page.locator('#template-form button[type="submit"]').click()
            page.get_by_text(template_label, exact=True).wait_for()
            page.locator('#settings-form button[type="submit"]').click()
            checks.append("modelos e configurações")

            # Finance uses receipt date for cash received and appointment date for service rows.
            today = datetime.now(ZONE).date()
            page.locator('[data-page="financeiro"]').click()
            finance_date = page.locator("#finance-date")
            with page.expect_response(lambda response: "received_at=gte." in response.url):
                finance_date.fill(today.isoformat())
                finance_date.dispatch_event("change")
            received_card = page.locator("#finance-summary .metric").filter(has_text="Recebido no período")
            expected_today = received_today_before + 5000
            received_card.locator("strong").wait_for()
            if received_card.locator("strong").inner_text().strip() != brl(expected_today):
                raise AssertionError("Relatório não contou o recebimento na data real.")
            with page.expect_response(lambda response: "received_at=gte." in response.url):
                finance_date.fill(future_day.isoformat())
                finance_date.dispatch_event("change")
            future_received = page.locator("#finance-summary .metric").filter(has_text="Recebido no período").locator("strong")
            if future_received.inner_text().strip() != brl(0):
                raise AssertionError("Relatório contou recebimento na data do atendimento, não na data real.")
            if not page.locator("#finance-list").get_by_text(procedure_name, exact=False).count():
                raise AssertionError("Relatório do dia do atendimento não listou o procedimento.")
            checks.append("consistência entre data do atendimento e do recebimento")

            # The day close starts with a pending appointment; the UI must prompt review first.
            page.locator('[data-page="agenda"]').click()
            page.locator("#date-picker").fill(closing_date.isoformat())
            page.locator("#date-picker").dispatch_event("change")
            page.locator("#quick-add").click()
            form = page.locator("#entry-form")
            form.locator('[name="client_id"]').select_option(client_id)
            form.locator('[name="procedure_id"]').select_option(procedure_id)
            form.locator('[name="date"]').fill(closing_date.isoformat())
            form.locator('[name="start"]').fill("14:00")
            form.locator('button[type="submit"]').click()
            page.locator("#closing-dialog").wait_for(state="visible", timeout=15000)
            page.set_viewport_size({"width": 390, "height": 844})
            assert_mobile_layout(page, "fechamento diário", 390)
            assert_mobile_dialog(page, "closing-dialog", 390)
            page.get_by_role("button", name="Revisar atendimento").click()
            form = page.locator("#entry-form")
            form.locator('[name="status"]').select_option("no_show")
            form.locator('button[type="submit"]').click()
            page.locator("#closing-dialog").wait_for(state="visible", timeout=15000)
            page.locator("#close-day").click()
            page.get_by_text(re.compile("Fechamento concluído", re.I)).wait_for()
            checks.append("revisão e fechamento diário")

            # Mobile layout and PWA static cache: no config, token, RPC or data endpoints in cache.
            page.set_viewport_size({"width": 390, "height": 844})
            dimensions = page.evaluate("({width:document.documentElement.clientWidth,scroll:document.documentElement.scrollWidth})")
            if dimensions["scroll"] > dimensions["width"] + 2:
                raise AssertionError("A interface excedeu a largura disponível no viewport móvel.")
            page.wait_for_function("navigator.serviceWorker && navigator.serviceWorker.getRegistrations().then(r=>r.length>0)", timeout=20000)
            page.evaluate("navigator.serviceWorker.ready.then(()=>true)")
            cache_paths = page.evaluate("""async () => {
              const names = await caches.keys(); const paths = [];
              for (const name of names) for (const request of await (await caches.open(name)).keys()) paths.push(new URL(request.url).pathname);
              return paths;
            }""")
            if any("config.js" in p or "/rest/" in p or "/auth/" in p for p in cache_paths):
                raise AssertionError("O PWA armazenou configuração ou dados da agenda no cache.")
            regs = page.evaluate("navigator.serviceWorker.getRegistrations().then(x=>x.length)")
            if regs < 1:
                raise AssertionError("Service worker da interface não foi registrado em localhost.")
            checks.append("responsividade móvel e cache estático do PWA")

            page.locator("#logout").click()
            page.locator("#login-screen").wait_for(state="visible")
            checks.append("logout e limpeza visual da sessão")
            if page_errors:
                raise AssertionError("A página registrou erro JavaScript durante os fluxos.")
            context.close()
            browser.close()
        for check in checks:
            print("PASS", check)
    finally:
        if thread.is_alive():
            server.shutdown()
        server.server_close()
        conn.rollback()
        try:
            cleanup_by_marker(conn, client_name, procedure_name, template_label,
                              closing_date)
            conn.commit()
            manifest.unlink(missing_ok=True)
        except Exception as cleanup_error:
            conn.rollback()
            report_failed("Limpeza das fixtures de interface", cleanup_error)
            print("CLEANUP PENDENTE: manifesto local preservado; erro:", type(cleanup_error).__name__, file=sys.stderr)
        conn.close()

    verify = connect_db(target, password)
    try:
        validate_database(verify, target)
        final_counts = {
            "clients": verify.execute("select count(*) from public.clients").fetchone()[0],
            "procedures": verify.execute("select count(*) from public.procedures").fetchone()[0],
            "entries": verify.execute("select count(*) from public.calendar_entries").fetchone()[0],
            "payments": verify.execute("select count(*) from public.appointment_payments").fetchone()[0],
            "closings": verify.execute("select count(*) from public.daily_closings").fetchone()[0],
            "contexts": verify.execute("select count(*) from private.agenda_financial_context").fetchone()[0],
        }
    finally:
        verify.close()
    if final_counts != baseline:
        raise RuntimeError("A limpeza não restaurou exatamente o baseline; consulte o manifesto local.")
    print("PASS limpeza exata; baseline e contexto financeiro restaurados")
    report_passed("Interface: baseline restaurado e contexto financeiro vazio")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(run())
    except Exception as exc:
        state = getattr(exc, "sqlstate", None)
        detail = f" SQLSTATE {state}." if state else ""
        print(f"FAIL {type(exc).__name__}.{detail} Detalhes omitidos para proteger credenciais e dados.", file=sys.stderr)
        raise SystemExit(1)
