"""Run isolated two-connection PostgreSQL race checks against madu-agenda-teste."""
from __future__ import annotations

import concurrent.futures
import json
import sys
import threading
import time
import uuid
from datetime import date, datetime, time as day_time, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

from automation_common import (
    TEST_ADMIN_UUID,
    connect_db,
    manifest_path,
    new_run_id,
    safe_cleanup,
    set_admin_claims,
    target_from_env,
    validate_database,
)
from reporting import failed as report_failed, passed as report_passed, stage as report_stage

ZONE = ZoneInfo("America/Sao_Paulo")
WAIT_SECONDS = 0.5
RESULT_TIMEOUT = 20


class ReportedChecks(list):
    def append(self, value):
        super().append(value)
        report_passed("Concorrência: " + value)


def db_counts(conn) -> dict[str, int]:
    with conn.cursor() as cur:
        cur.execute("select count(*) from public.clients")
        clients = cur.fetchone()[0]
        cur.execute("select count(*) from public.procedures")
        procedures = cur.fetchone()[0]
        cur.execute("select count(*) from public.calendar_entries")
        entries = cur.fetchone()[0]
        cur.execute("select count(*) from public.appointment_payments")
        payments = cur.fetchone()[0]
        cur.execute("select count(*) from public.daily_closings")
        closings = cur.fetchone()[0]
        cur.execute("select count(*) from private.agenda_financial_context")
        contexts = cur.fetchone()[0]
    return {"clients": clients, "procedures": procedures, "entries": entries,
            "payments": payments, "closings": closings, "contexts": contexts}


def pick_empty_dates(conn, count: int) -> list[date]:
    found: list[date] = []
    today = datetime.now(ZONE).date()
    with conn.cursor() as cur:
        for offset in range(2, 370):
            candidate = today - timedelta(days=offset)
            cur.execute("""
                select not exists(select 1 from public.calendar_entries
                                  where (starts_at at time zone 'America/Sao_Paulo')::date=%s)
                   and not exists(select 1 from public.daily_closings where closing_date=%s)
            """, (candidate, candidate))
            if cur.fetchone()[0]:
                found.append(candidate)
                if len(found) == count:
                    return found
    raise RuntimeError("Não há datas passadas vazias suficientes para as corridas; nenhum teste foi iniciado.")


def pick_empty_future_date(conn) -> date:
    today = datetime.now(ZONE).date()
    with conn.cursor() as cur:
        for offset in range(30, 400):
            candidate = today + timedelta(days=offset)
            cur.execute("""
                select not exists(select 1 from public.calendar_entries
                                  where (starts_at at time zone 'America/Sao_Paulo')::date=%s)
                   and not exists(select 1 from public.daily_closings where closing_date=%s)
            """, (candidate, candidate))
            if cur.fetchone()[0]:
                return candidate
    raise RuntimeError("Não há data futura vazia para a corrida de horários; nenhum teste foi iniciado.")


def entry_times(day: date, hour: int = 10) -> tuple[datetime, datetime]:
    start = datetime.combine(day, day_time(hour, 0), ZONE)
    return start, start + timedelta(minutes=60)


def insert_entry(conn, entry_id: str, client_id: str, procedure_id: str,
                 title: str, day: date, hour: int = 10) -> None:
    start, end = entry_times(day, hour)
    with conn.cursor() as cur:
        cur.execute("""
            insert into public.calendar_entries
              (id,kind,client_id,procedure_id,title,starts_at,ends_at,status,amount_cents)
            values (%s::uuid,'appointment',%s::uuid,%s::uuid,%s,%s,%s,'scheduled',5000)
        """, (entry_id, client_id, procedure_id, title, start, end))


def call_payment(conn, entry_id: str, operation_id: str, amount: int = 0,
                 method: str = "pix", finalize: bool = False) -> dict:
    parts = [] if amount == 0 else [{"method": method, "amount_cents": amount}]
    with conn.cursor() as cur:
        set_admin_claims(cur)
        cur.execute("select public.agenda_record_payments(%s::uuid,%s::uuid,%s::jsonb,0,%s,%s)",
                    (entry_id, operation_id, json.dumps(parts), "automação concorrência fictícia", finalize))
        return cur.fetchone()[0]


def finalize_without_receipt(conn, entry_id: str) -> None:
    conn.execute("begin")
    result = call_payment(conn, entry_id, str(uuid.uuid4()), finalize=True)
    if result.get("pending_cents") != 5000:
        raise AssertionError("Atendimento pendente de recebimento não foi finalizado como esperado.")
    conn.commit()


def close_day(conn, closing_date: date) -> dict:
    with conn.cursor() as cur:
        set_admin_claims(cur)
        cur.execute("select public.agenda_close_day(%s::date)", (closing_date,))
        return cur.fetchone()[0]


def start_blocking_pair(conn_a, action_a, action_b, expected_b_sqlstate: str | None = None):
    """Hold A's transaction while an independent B transaction reaches the same lock."""
    observer = connect_db(password=DB_PASSWORD, application_name="madu-agenda-test-automation-observer")
    conn_a.execute("begin")
    try:
        action_a(conn_a)
    except Exception:
        conn_a.rollback()
        observer.close()
        raise
    started = threading.Event()

    def run_b():
        conn_b = connect_db(password=DB_PASSWORD, application_name="madu-agenda-test-automation-b")
        try:
            conn_b.execute("begin")
            started.set()
            result = action_b(conn_b)
            conn_b.commit()
            return (result, None)
        except Exception as exc:  # retain only SQLSTATE, never exception text/connection info
            state = getattr(exc, "sqlstate", None)
            conn_b.rollback()
            return (None, state)
        finally:
            conn_b.close()

    executor = concurrent.futures.ThreadPoolExecutor(max_workers=1)
    future = executor.submit(run_b)
    if not started.wait(RESULT_TIMEOUT):
        conn_a.rollback()
        observer.close()
        executor.shutdown(wait=True)
        raise AssertionError("A conexão concorrente B não iniciou.")
    blocked = False
    deadline = time.monotonic() + RESULT_TIMEOUT
    while time.monotonic() < deadline and not future.done():
        with observer.cursor() as cur:
            cur.execute("select exists(select 1 from pg_stat_activity where application_name='madu-agenda-test-automation-b' and wait_event_type='Lock')")
            blocked = cur.fetchone()[0]
        if blocked:
            break
        time.sleep(WAIT_SECONDS)
    conn_a.commit()
    try:
        result, sqlstate = future.result(timeout=RESULT_TIMEOUT)
    finally:
        observer.close()
        executor.shutdown(wait=True)
    if not blocked:
        raise AssertionError("A segunda conexão não aguardou o bloqueio esperado.")
    if sqlstate != expected_b_sqlstate:
        raise AssertionError(f"SQLSTATE inesperado na conexão B: {sqlstate or 'sem erro'}.")
    return result


def verify_deadlock_detection(conn_a, first_id: str, second_id: str) -> None:
    """Create a bounded row-lock cycle; PostgreSQL must abort exactly one session."""
    conn_a.execute("begin")
    conn_a.execute("select id from public.calendar_entries where id=%s::uuid for update", (first_id,))
    second_locked = threading.Event()

    def lock_in_reverse_order():
        conn_b = connect_db(password=DB_PASSWORD, application_name="madu-agenda-test-deadlock-b")
        try:
            conn_b.execute("begin")
            conn_b.execute("select id from public.calendar_entries where id=%s::uuid for update", (second_id,))
            second_locked.set()
            conn_b.execute("select id from public.calendar_entries where id=%s::uuid for update", (first_id,))
            conn_b.commit()
            return None
        except Exception as exc:
            state = getattr(exc, "sqlstate", None)
            conn_b.rollback()
            return state
        finally:
            conn_b.close()

    with concurrent.futures.ThreadPoolExecutor(max_workers=1) as executor:
        future = executor.submit(lock_in_reverse_order)
        if not second_locked.wait(RESULT_TIMEOUT):
            conn_a.rollback()
            raise AssertionError("Sessão B não obteve seu primeiro lock no cenário de deadlock.")
        state_a = None
        try:
            conn_a.execute("select id from public.calendar_entries where id=%s::uuid for update", (second_id,))
            conn_a.commit()
        except Exception as exc:
            state_a = getattr(exc, "sqlstate", None)
            conn_a.rollback()
        state_b = future.result(timeout=RESULT_TIMEOUT)
    if [state_a, state_b].count("40P01") != 1 or [state_a, state_b].count(None) != 1:
        raise AssertionError("Esperava exatamente um SQLSTATE 40P01 e uma transação concluída.")


def main() -> int:
    global DB_PASSWORD
    target = target_from_env()
    report_stage("concorrência PostgreSQL")
    manifest = manifest_path()
    manifest.parent.mkdir(parents=True, exist_ok=True)
    if manifest.exists():
        raise RuntimeError("Existe um manifesto de execução anterior. Resolva-o com --cleanup-manifest antes de iniciar outra rodada.")
    from automation_common import db_password
    DB_PASSWORD = db_password()
    conn = connect_db(target, DB_PASSWORD)
    validate_database(conn, target)
    report_passed("Conexão e identidade do banco de teste")
    before = db_counts(conn)
    if before["contexts"] != 0:
        raise RuntimeError("A tabela de contexto já contém linhas; teste interrompido sem gravar.")
    dates = pick_empty_dates(conn, 5)
    future_day = pick_empty_future_date(conn)
    run_id = new_run_id()
    client_id, procedure_id = str(uuid.uuid4()), str(uuid.uuid4())
    entries = {name: str(uuid.uuid4()) for name in
               ("overlap_a", "overlap_b", "duplicate", "close_close", "pay_then_close", "close_then_pay", "update_close", "deadlock_a", "deadlock_b")}
    operation_ids = {name: str(uuid.uuid4()) for name in ("duplicate", "pay_then_close", "close_then_pay")}
    plan = {
        "project_ref": target.project_ref,
        "run_id": run_id,
        "client_ids": [client_id],
        "procedure_ids": [procedure_id],
        "entry_ids": list(entries.values()),
        "closing_dates": [d.isoformat() for d in dates[1:]],
        "template_ids": [],
        "baseline_counts": before,
    }
    manifest.write_text(json.dumps(plan, indent=2), encoding="utf-8")
    results: list[str] = ReportedChecks()
    try:
        with conn.cursor() as cur:
            cur.execute("insert into public.clients(id,name,phone,active) values (%s::uuid,%s,%s,true)",
                        (client_id, f"TESTE CONCORRÊNCIA {run_id}", "11999990091"))
            cur.execute("insert into public.procedures(id,name,duration_minutes,price_cents,color,active) values (%s::uuid,%s,60,5000,'#C07E83',true)",
                        (procedure_id, f"TESTE CONCORRÊNCIA {run_id}"))
            insert_entry(conn, entries["duplicate"], client_id, procedure_id, "Pagamento duplicado", dates[0], 10)
            insert_entry(conn, entries["close_close"], client_id, procedure_id, "Fechamento simultâneo", dates[1], 10)
            insert_entry(conn, entries["pay_then_close"], client_id, procedure_id, "Pagamento durante fechamento", dates[2], 10)
            insert_entry(conn, entries["close_then_pay"], client_id, procedure_id, "Pagamento posterior", dates[3], 10)
            insert_entry(conn, entries["update_close"], client_id, procedure_id, "Alteração durante fechamento", dates[4], 10)
            insert_entry(conn, entries["deadlock_a"], client_id, procedure_id, "Deadlock A", dates[0], 12)
            insert_entry(conn, entries["deadlock_b"], client_id, procedure_id, "Deadlock B", dates[0], 14)
        conn.commit()
        # Two independent transactions contend on the existing GiST exclusion constraint.
        def insert_overlap_a(c):
            insert_entry(c, entries["overlap_a"], client_id, procedure_id, "Overlap A", future_day, 10)
        def insert_overlap_b(c):
            insert_entry(c, entries["overlap_b"], client_id, procedure_id, "Overlap B", future_day, 10)
        start_blocking_pair(conn, insert_overlap_a, insert_overlap_b, "23P01")
        results.append("horários sobrepostos: 23P01 após espera")

        verify_deadlock_detection(conn, entries["deadlock_a"], entries["deadlock_b"])
        results.append("deadlock controlado: uma transação abortada com 40P01")

        for name in ("duplicate", "close_close", "pay_then_close", "close_then_pay"):
            finalize_without_receipt(conn, entries[name])

        # Same idempotency key: B waits for A, then returns duplicate=true.
        op = operation_ids["duplicate"]
        duplicate_result = start_blocking_pair(
            conn,
            lambda c: call_payment(c, entries["duplicate"], op, 1000, "pix", False),
            lambda c: call_payment(c, entries["duplicate"], op, 1000, "pix", False),
            None,
        )
        if not duplicate_result or duplicate_result.get("duplicate") is not True:
            raise AssertionError("A repetição concorrente não retornou duplicate=true.")
        with conn.cursor() as cur:
            cur.execute("select count(*) from public.appointment_payments where entry_id=%s::uuid", (entries["duplicate"],))
            if cur.fetchone()[0] != 1:
                raise AssertionError("A mesma operação criou mais de um pagamento.")
        results.append("pagamento idempotente: duplicate=true, uma parcela")

        # Concurrent closings: the second transaction waits, then receives unique_violation.
        date_close_close = dates[1]
        close_result = start_blocking_pair(
            conn,
            lambda c: close_day(c, date_close_close),
            lambda c: close_day(c, date_close_close),
            "23505",
        )
        if not close_result or close_result.get("pending_cents") != 5000:
            raise AssertionError("Snapshot do fechamento simultâneo inesperado.")
        results.append("fechamento simultâneo: uma gravação, segunda chamada 23505")

        # Payment first, closing waits: snapshot contains the committed receipt.
        first_date = dates[2]
        first_op = operation_ids["pay_then_close"]
        first_snapshot = start_blocking_pair(
            conn,
            lambda c: call_payment(c, entries["pay_then_close"], first_op, 1000, "pix", False),
            lambda c: close_day(c, first_date),
            None,
        )
        if not first_snapshot or first_snapshot.get("received_cents") != 1000 or first_snapshot.get("pending_cents") != 4000:
            raise AssertionError("Fechamento não incluiu o pagamento confirmado antes do lock.")
        results.append("pagamento durante fechamento: snapshot inclui recebimento anterior")

        # Closing first, payment waits: the late receipt is accepted without rewriting snapshot.
        second_date = dates[3]
        second_op = operation_ids["close_then_pay"]
        close_snapshot = start_blocking_pair(
            conn,
            lambda c: close_day(c, second_date),
            lambda c: call_payment(c, entries["close_then_pay"], second_op, 1000, "cash", False),
            None,
        )
        if not close_snapshot or close_snapshot.get("received_cents") != 0 or close_snapshot.get("pending_cents") != 5000:
            raise AssertionError("Snapshot do fechamento inicial deveria manter o saldo sem recebimento.")
        with conn.cursor() as cur:
            cur.execute("select snapshot->>'received_cents', snapshot->>'pending_cents' from public.daily_closings where closing_date=%s", (second_date,))
            snapshot = cur.fetchone()
        if snapshot != ("0", "5000"):
            raise AssertionError("O recebimento tardio alterou o snapshot original.")
        results.append("recebimento após fechamento: permitido, snapshot preservado")

        # Updating status and closing serialize on the day lock without a lock cycle.
        last_date = dates[4]
        def mark_no_show(c):
            with c.cursor() as cur:
                set_admin_claims(cur)
                cur.execute("update public.calendar_entries set status='no_show' where id=%s::uuid", (entries["update_close"],))
        status_snapshot = start_blocking_pair(conn, mark_no_show, lambda c: close_day(c, last_date), None)
        if not status_snapshot or status_snapshot.get("no_show") != 1:
            raise AssertionError("Fechamento não observou a atualização serializada do atendimento.")
        results.append("alteração versus fechamento: estado serializado sem deadlock")

        with conn.cursor() as cur:
            cur.execute("select count(*) from private.agenda_financial_context")
            if cur.fetchone()[0] != 0:
                raise AssertionError("Há contexto financeiro residual após as corridas.")
        conn.commit()
        report_passed("Concorrência: contexto financeiro sem resíduos")
        for result in results:
            print("PASS", result)
    finally:
        try:
            conn.rollback()
            safe_cleanup(conn, plan["entry_ids"], plan["client_ids"], plan["procedure_ids"],
                         plan["closing_dates"], plan["template_ids"])
            conn.commit()
            manifest.unlink(missing_ok=True)
        except Exception as cleanup_error:
            conn.rollback()
            report_failed("Limpeza das fixtures de concorrência", cleanup_error)
            print("CLEANUP PENDENTE: manifesto local preservado; erro:", type(cleanup_error).__name__, file=sys.stderr)
        conn.close()
    after_conn = connect_db(target, DB_PASSWORD)
    try:
        validate_database(after_conn, target)
        after = db_counts(after_conn)
    finally:
        after_conn.close()
    if after != before:
        raise RuntimeError("A limpeza não restaurou exatamente a contagem de baseline; verifique o manifesto local.")
    print("PASS baseline restaurado; contexto financeiro vazio")
    report_passed("Limpeza: baseline restaurado e contexto financeiro vazio")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        state = getattr(exc, "sqlstate", None)
        detail = f" SQLSTATE {state}." if state else ""
        print(f"FAIL {type(exc).__name__}.{detail} Detalhes omitidos para não expor dados de conexão.", file=sys.stderr)
        raise SystemExit(1)
