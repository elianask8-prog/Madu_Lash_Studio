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



legacy = False
requests = []
original_respond = respond

def respond(route):
    url = urlsplit(route.request.url)
    name = url.path.split("/")[-1]

    if url.hostname == "fake.supabase.co" and route.request.method == "POST":
        if name == "agenda_book_batch":
            requests.append(route.request.post_data_json)
            headers = {"Access-Control-Allow-Origin": "*"}
            if len(requests) == 1:
                return route.fulfill(
                    status=503,
                    headers=headers,
                    json={"code": "TEST_RETRY"}
                )
            return route.fulfill(
                headers=headers,
                json={"created_count": 2, "duplicate": False}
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
    page.wait_for_selector("#calendar .day-cell")

    page.click("#quick-add")
    page.select_option("#entry-client", "1")

    def add_procedure(price, duration):
        page.select_option("#entry-procedure", "1")
        page.click("#add-procedure-item")
        row = page.locator(".v11-procedure-row").last
        row.locator('input[type="number"]').nth(0).fill(price)
        row.locator('input[type="number"]').nth(1).fill(duration)

    page.fill('#entry-form [name="start"]', "09:00")
    add_procedure("50.00", "30")
    add_procedure("25.00", "20")

    page.get_by_role("button", name="Guardar", exact=False).click()

    page.fill('#entry-form [name="start"]', "14:00")
    add_procedure("80.00", "60")

    save = page.locator('#entry-form button[type="submit"]')

    save.click()
    expect(page.locator("#entry-form .form-error")).not_to_have_text("")
    assert len(requests) == 1

    first = requests[0]
    appointments = first["p_appointments"]

    assert len(appointments) == 2
    assert len(appointments[0]["selection"]) == 2
    assert appointments[0]["amount_cents"] == 7500
    assert appointments[0]["duration_minutes"] == 50
    assert appointments[1]["amount_cents"] == 8000
    assert appointments[1]["duration_minutes"] == 60
    assert appointments[0]["entry_id"] != appointments[1]["entry_id"]

    print("PASS: Agendamentos em lote")
    print("PASS: Procedimentos personalizados")
    print("PASS: Totais monetarios e duracoes")

    save.click()
    expect(page.locator("#entry-dialog")).not_to_be_visible()

    assert len(requests) == 2
    assert requests[0] == requests[1]

    print("PASS: Reenvio com identificadores preservados")

    assert not errors, errors
    browser.close()
    print("PASS: BLOCO V1.1 - AGENDAMENTOS")
