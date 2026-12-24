"""Smoke test offline. All browser traffic is intercepted."""
import os
import re
from pathlib import Path
from urllib.parse import urlsplit

from playwright.sync_api import expect, sync_playwright

root = Path(__file__).resolve().parent
os.environ["PLAYWRIGHT_BROWSERS_PATH"] = str(root / ".playwright-browsers")
admin = root.parent / "admin"
legacy = True
errors = []
created = {"clients": [], "procedures": []}
settings = {"closing_time": "20:00", "establishment_name": "Teste"}
denied = None


def respond(route):
    url = urlsplit(route.request.url)
    name = url.path.split("/")[-1]
    if url.hostname == "localhost":
        if name == "config.js":
            return route.fulfill(content_type="application/javascript", body=
                'window.AGENDA_CONFIG={supabaseUrl:"https://fake.supabase.co",anonKey:"fake"}')
        if name == "index.html":
            html = re.sub(r"https://[a-z0-9]+\.supabase.co", "https://fake.supabase.co",
                          (admin / name).read_text(encoding="utf8"))
            return route.fulfill(content_type="text/html", body=html)
        if name and (admin / name).is_file():
            return route.fulfill(path=admin / name)
    if url.hostname != "fake.supabase.co":
        return route.abort()
    headers = {"Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "*",
               "Access-Control-Allow-Methods": "GET,POST,PATCH"}
    if route.request.method == "OPTIONS":
        return route.fulfill(headers=headers, status=204)
    if name == denied:
        return route.fulfill(headers=headers, status=403, json={"code": "42501"})
    if name in created and route.request.method == "POST":
        created[name].append(dict(route.request.post_data_json, id="2"))
        return route.fulfill(headers=headers, status=201, body="")
    if legacy and name in ("agenda_settings", "message_templates", "appointment_payments"):
        return route.fulfill(headers=headers, status=404, json={"code": "PGRST205"})
    if name == "agenda_settings" and route.request.method == "PATCH":
        settings.update(route.request.post_data_json)
        return route.fulfill(headers=headers, json=[settings])
    row = {"id": "1", "active": True, "name": "Teste", "duration_minutes": 60, "price_cents": 1234}
    data = {"token": {"access_token": "fake", "refresh_token": "fake", "expires_in": 3600,
                      "user": {"id": "1"}}, "is_agenda_admin": True,
            "clients": [row, *created["clients"]], "procedures": [row, *created["procedures"]],
            "agenda_settings": [settings],
            "appointment_payments": [{"amount_cents": 4321 if "eq.true" in url.query else 1234}]}
    return route.fulfill(headers=headers, json=data.get(name, []))



from datetime import datetime, timezone, timedelta

legacy = False
requests = []
original_respond = respond

zone = timezone(timedelta(hours=-3))
day = datetime.now(zone).strftime("%Y-%m-%d")

entry = {
    "id": "10",
    "kind": "appointment",
    "client_id": "1",
    "procedure_id": "1",
    "title": "Atendimento teste",
    "starts_at": day + "T12:00:00.000Z",
    "ends_at": day + "T13:00:00.000Z",
    "status": "completed",
    "amount_cents": 10000,
    "discount_cents": 0,
    "revision": 3,
    "notes": None
}

items = [{
    "item_id": "20",
    "procedure_id": "1",
    "position": 1,
    "procedure_name": "Procedimento teste",
    "price_cents": 10000,
    "duration_minutes": 60,
    "legacy": False
}]

balance = {
    "entry_id": "10",
    "status": "completed",
    "revision": 3,
    "received_cents": 10000,
    "amount_cents": 10000,
    "discount_cents": 0
}

def respond(route):
    url = urlsplit(route.request.url)
    name = url.path.split("/")[-1]
    method = route.request.method

    headers = {
        "Access-Control-Allow-Origin": "*",
        "Access-Control-Allow-Headers": "*",
        "Access-Control-Allow-Methods": "GET,POST,PATCH"
    }

    if url.hostname == "fake.supabase.co":
        if name == "calendar_entries" and method == "GET":
            return route.fulfill(headers=headers, json=[entry])

        if method == "POST":
            if name == "agenda_get_appointment_items":
                return route.fulfill(headers=headers, json=items)

            if name == "agenda_get_financial_balance":
                return route.fulfill(headers=headers, json=balance)

            if name == "agenda_correct_completed":
                requests.append(route.request.post_data_json)

                if len(requests) == 1:
                    return route.fulfill(
                        headers=headers,
                        status=503,
                        json={"code": "TEST_RETRY"}
                    )

                entry["revision"] = 4
                entry["amount_cents"] = 8000
                entry["discount_cents"] = 500

                return route.fulfill(
                    headers=headers,
                    json={"revision": 4}
                )

    return original_respond(route)

with sync_playwright() as pw:
    browser = pw.chromium.launch()
    page = browser.new_page(service_workers="block")
    page.set_default_timeout(10000)
    page.route("**/*", respond)
    page.on("pageerror", lambda error: errors.append(str(error)))

    page.goto("http://localhost/admin/index.html")
    page.fill("#email", "teste@example.invalid")
    page.fill("#password", "ficticia")
    page.click("#login-form button")

    page.locator("#calendar .event-chip.status-completed").click()

    save = page.locator('#entry-form button[type="submit"]')
    expect(save).to_be_enabled()

    row = page.locator(".v11-procedure-row").first
    row.locator('input[type="number"]').nth(0).fill("80.00")
    row.locator('input[type="number"]').nth(1).fill("45")

    reason = page.locator(
        "#entry-form .v11-panel textarea"
    )

    discount = page.get_by_role(
        "spinbutton",
        name="Desconto corrigido (R$)",
        exact=True
    )

    discount.fill("5.00")

    save.click()

    expect(
        page.locator("#entry-form .form-error")
    ).not_to_have_text("")

    assert len(requests) == 0
    print("PASS: Correcao sem justificativa recusada")

    reason.fill("Correcao ficticia para teste automatizado")

    page.once("dialog", lambda dialog: dialog.dismiss())
    save.click()

    assert len(requests) == 0
    print("PASS: Cancelamento da correcao")

    page.once("dialog", lambda dialog: dialog.accept())
    save.click()

    expect(
        page.locator("#entry-form .form-error")
    ).not_to_have_text("")

    assert len(requests) == 1
    body = requests[0]

    assert body["p_entry_id"] == "10"
    assert body["p_expected_revision"] == 3
    assert body["p_expected_received_cents"] == 10000
    assert body["p_expected_amount_cents"] == 8000
    assert body["p_expected_duration_minutes"] == 45
    assert body["p_discount_cents"] == 500
    assert body["p_confirm_adjustment"] is True
    assert body["p_reason"]
    assert body["p_operation_id"]

    print("PASS: Parametros financeiros da correcao")
    print("PASS: Revisao e justificativa enviadas")

    page.once("dialog", lambda dialog: dialog.accept())
    save.click()

    expect(page.locator("#entry-dialog")).not_to_be_visible()

    assert len(requests) == 2
    assert requests[0] == requests[1]

    print("PASS: Reenvio da correcao com mesmo identificador")

    assert not errors, errors

    browser.close()
    print("PASS: BLOCO V1.1 - CORRECAO")
