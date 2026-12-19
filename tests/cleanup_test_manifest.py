"""Remove only fixtures recorded by an interrupted local test run manifest."""
from __future__ import annotations

import json
import sys

from automation_common import connect_db, manifest_path, safe_cleanup, target_from_env, validate_database


def main() -> int:
    target = target_from_env()
    path = manifest_path()
    if not path.exists():
        print("Nenhum manifesto de execução pendente.")
        return 0
    state = json.loads(path.read_text(encoding="utf-8"))
    if state.get("project_ref") != target.project_ref:
        raise RuntimeError("O manifesto pertence a outro project ref; limpeza recusada.")
    conn = connect_db(target)
    try:
        validate_database(conn, target)
        if "entry_ids" in state:
            safe_cleanup(conn, state.get("entry_ids", []), state.get("client_ids", []),
                         state.get("procedure_ids", []), state.get("closing_dates", []),
                         state.get("template_ids", []))
        else:
            with conn.cursor() as cur:
                cur.execute("select id from public.clients where name=%s", (state["client_name"],))
                clients = [str(row[0]) for row in cur.fetchall()]
                cur.execute("select id from public.procedures where name=%s", (state["procedure_name"],))
                procedures = [str(row[0]) for row in cur.fetchall()]
                cur.execute("select id from public.calendar_entries where client_id=any(%s::uuid[])", (clients,))
                entries = [str(row[0]) for row in cur.fetchall()]
                cur.execute("select id from public.message_templates where label=%s", (state["template_label"],))
                templates = [row[0] for row in cur.fetchall()]
            safe_cleanup(conn, entries, clients, procedures, [state["closing_date"]], templates)
        conn.commit()
        path.unlink()
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()
    print("Limpeza exata do manifesto concluída no alvo de teste.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        state = getattr(exc, "sqlstate", None)
        suffix = f" SQLSTATE {state}." if state else ""
        print(f"Falha de limpeza: {type(exc).__name__}.{suffix} Manifesto preservado; detalhes ocultos.", file=sys.stderr)
        raise SystemExit(1)
