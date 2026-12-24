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

clients = [
    {"id": "1", "name": "Cliente sem historico", "active": True},
    {"id": "2", "name": "Cliente com historico", "active": True}
]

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
        if name == "clients" and method == "GET":
            return route.fulfill(headers=headers, json=clients)

        if name == "agenda_remove_client" and method == "POST":
            body = route.request.post_data_json
            requests.append(body)

            assert body["p_confirm"] is True

            if body["p_client_id"] == "1":
                clients[:] = [c for c in clients if c["id"] != "1"]
                return route.fulfill(headers=headers, json="deleted")

            if body["p_client_id"] == "2":
                clients[0]["active"] = False
                return route.fulfill(headers=headers, json="archived")

            raise AssertionError("Cliente inesperada.")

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
    page.click('[data-page="clientes"]')

    cards = page.locator("#clients-list .record-card")
    expect(cards).to_have_count(2)

    def removal_button(name):
        card = cards.filter(has_text=name)
        button = card.get_by_role(
            "button",
            name=re.compile("remover|excluir|arquivar", re.I)
        )
        expect(button).to_have_count(1)
        return button

    page.once("dialog", lambda dialog: dialog.dismiss())
    removal_button("Cliente sem historico").click()

    assert len(requests) == 0
    expect(cards).to_have_count(2)
    print("PASS: Cancelamento preserva cadastro")

    page.once("dialog", lambda dialog: dialog.accept())
    removal_button("Cliente sem historico").click()

    expect(cards).to_have_count(1)
    assert requests[0]["p_client_id"] == "1"
    assert not any(c["id"] == "1" for c in clients)
    print("PASS: Exclusao sem historico")

    page.once("dialog", lambda dialog: dialog.accept())
    removal_button("Cliente com historico").click()

    expect(cards).to_have_count(0)
    assert requests[1]["p_client_id"] == "2"
    assert clients[0]["id"] == "2"
    assert clients[0]["active"] is False
    print("PASS: Arquivamento com historico")

    assert len(requests) == 2
    assert not errors, errors

    browser.close()
    print("PASS: BLOCO V1.1 - CLIENTES")
