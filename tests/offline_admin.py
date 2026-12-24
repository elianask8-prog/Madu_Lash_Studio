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


with sync_playwright() as pw:
    browser = pw.chromium.launch()
    page = browser.new_page(service_workers="block")
    page.set_default_timeout(3000)
    page.route("**/*", respond)
    page.on("pageerror", lambda error: errors.append(str(error)))
    page.goto("http://localhost/admin/index.html")
    page.fill("#email", "teste@example.invalid")
    page.fill("#password", "ficticia")
    page.click("#login-form button")
    page.wait_for_selector("#app-message:text('Bloco 05')")
    page.wait_for_selector("#calendar .day-cell")
    for name in ("clientes", "procedimentos"):
        denied = "procedures" if name == "clientes" else "clients"
        page.click(f'[data-page="{name}"]')
        page.wait_for_selector(f"#page-{name} .record-card")
        kind = "client" if name == "clientes" else "procedure"
        page.click(f"#new-{kind}")
        page.fill(f'#{kind}-form [name="name"]', "Novo teste")
        if kind == "procedure":
            page.fill('#procedure-form [name="price"]', "50.00")
            page.fill('#procedure-form [name="duration"]', "60")
        page.click(f'#{kind}-form button[type="submit"]')
        expect(page.locator(f"#page-{name} .record-card")).to_have_count(2)
    denied = None
    page.click('[data-page="financeiro"]')
    page.wait_for_selector("#app-message:text('Bloco 05')")
    page.click('[data-page="clientes"]')
    expect(page.locator("#app-message")).to_have_text("")
    page.click('[data-page="configuracoes"]')
    page.wait_for_selector("#app-message:text('Bloco 05')")
    legacy = False
    for width in (320, 375, 430, 768, 1280):
        page.set_viewport_size({"width": width, "height": 800})
        for name in ("agenda", "clientes", "procedimentos", "financeiro", "configuracoes"):
            if name == "financeiro":
                with page.expect_response(lambda r: r.request.method == "GET" and
                                          "received_at_is_estimated=eq.true" in r.url):
                    page.click(f'[data-page="{name}"]')
            else:
                page.click(f'[data-page="{name}"]')
            expect(page.locator("#app-message")).to_have_text("")
            if name == "financeiro":
                expect(page.locator("#finance-summary")).to_contain_text("12,34")
                expect(page.locator("#finance-summary")).to_contain_text("43,21")
            if name == "configuracoes":
                expect(page.locator("#establishment-name")).to_have_value("Teste")
                assert page.eval_on_selector_all("#settings-form input",
                    "els => new Set(els.map(e=>e.offsetLeft+'-'+e.offsetWidth)).size === 1")
            extra = page.evaluate("document.documentElement.scrollWidth - innerWidth")
            if extra or page.inner_text("#app-message"):
                errors.append((width, name, extra, page.inner_text("#app-message")))
    page.fill("#establishment-name", "Nome ficticio")
    page.click('#settings-form button[type="submit"]')
    expect(page.locator("#app-message")).to_contain_text("salvas")
    assert settings["establishment_name"] == "Nome ficticio"
    page.click('[data-page="financeiro"]')
    expect(page.locator("#app-message")).to_have_text("")
    denied = "appointment_payments"
    page.fill("#finance-date", "2026-01-01")
    expect(page.locator("#app-message")).to_contain_text("42501")
    expect(page.locator("#finance-summary .metric")).to_have_count(0)
    browser.close()
    assert not errors, errors
    print("PASS")
