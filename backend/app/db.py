"""SQLite pristup. Sav SQL je u ovom fajlu, da bi prelazak na drugu bazu bio izmena samo ovde."""

import sqlite3
import time
from contextlib import contextmanager
from datetime import datetime, timezone

from . import config

SCHEMA = """
CREATE TABLE IF NOT EXISTS orders (
    id              TEXT PRIMARY KEY,           -- = MERCHANTPAYMENTID
    player_id       TEXT NOT NULL,
    product_id      TEXT NOT NULL,
    amount          TEXT NOT NULL,
    currency        TEXT NOT NULL,
    session_token   TEXT,
    status          TEXT NOT NULL DEFAULT 'PENDING',   -- PENDING | PAID | FAILED
    message         TEXT,                       -- poruka za igraca kad je FAILED
    pg_tran_id      TEXT,
    last_checked_at REAL,                       -- poslednji QUERYTRANSACTION (unix sekunde)
    created_at      TEXT NOT NULL,
    updated_at      TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS orders_player ON orders (player_id, status);
"""


def _now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


@contextmanager
def _connect():
    conn = sqlite3.connect(config.DB_PATH, timeout=10)
    conn.row_factory = sqlite3.Row
    try:
        with conn:  # commit na uspeh, rollback na izuzetak
            yield conn
    finally:
        conn.close()


def init_db() -> None:
    with _connect() as conn:
        conn.executescript(SCHEMA)


def create_order(order_id: str, player_id: str, product_id: str, amount: str, currency: str) -> None:
    now = _now()
    with _connect() as conn:
        conn.execute(
            "INSERT INTO orders (id, player_id, product_id, amount, currency, created_at, updated_at)"
            " VALUES (?, ?, ?, ?, ?, ?, ?)",
            (order_id, player_id, product_id, amount, currency, now, now),
        )


def set_session_token(order_id: str, session_token: str) -> None:
    with _connect() as conn:
        conn.execute(
            "UPDATE orders SET session_token = ?, updated_at = ? WHERE id = ?",
            (session_token, _now(), order_id),
        )


def get_order(order_id: str) -> dict | None:
    with _connect() as conn:
        row = conn.execute("SELECT * FROM orders WHERE id = ?", (order_id,)).fetchone()
    return dict(row) if row else None


def paid_product_ids(player_id: str) -> list[str]:
    """Proizvodi za koje igrac ima bar jedan PAID order."""
    with _connect() as conn:
        rows = conn.execute(
            "SELECT DISTINCT product_id FROM orders WHERE player_id = ? AND status = 'PAID'"
            " ORDER BY product_id",
            (player_id,),
        ).fetchall()
    return [r["product_id"] for r in rows]


def recent_pending_orders(player_id: str, max_age_s: float) -> list[dict]:
    """PENDING orderi igraca napravljeni u poslednjih max_age_s sekundi."""
    since = datetime.fromtimestamp(time.time() - max_age_s, timezone.utc).isoformat(timespec="seconds")
    with _connect() as conn:
        rows = conn.execute(
            "SELECT * FROM orders WHERE player_id = ? AND status = 'PENDING' AND created_at >= ?",
            (player_id, since),
        ).fetchall()
    return [dict(r) for r in rows]


def mark_paid(order_id: str, pg_tran_id: str | None) -> bool:
    """Prelaz u PAID. Vraca True samo prvi put (idempotentno).

    Dozvoljen je i prelaz FAILED -> PAID: ako MSU potvrdi da je novac skinut,
    igrac mora da dobije ono sto je platio.
    """
    with _connect() as conn:
        cur = conn.execute(
            "UPDATE orders SET status = 'PAID', pg_tran_id = ?, message = NULL, updated_at = ?"
            " WHERE id = ? AND status != 'PAID'",
            (pg_tran_id, _now(), order_id),
        )
        return cur.rowcount == 1


def mark_failed(order_id: str, message: str) -> bool:
    """Prelaz PENDING -> FAILED. PAID order se nikad ne vraca u FAILED."""
    with _connect() as conn:
        cur = conn.execute(
            "UPDATE orders SET status = 'FAILED', message = ?, updated_at = ?"
            " WHERE id = ? AND status = 'PENDING'",
            (message, _now(), order_id),
        )
        return cur.rowcount == 1


def claim_status_check(order_id: str, min_interval_s: float) -> bool:
    """Atomski odlucuje da li sme novi QUERYTRANSACTION za ovaj order.

    True ako je order PENDING i od poslednje provere je proslo bar min_interval_s.
    """
    now = time.time()
    with _connect() as conn:
        cur = conn.execute(
            "UPDATE orders SET last_checked_at = ?"
            " WHERE id = ? AND status = 'PENDING'"
            " AND (last_checked_at IS NULL OR last_checked_at <= ?)",
            (now, order_id, now - min_interval_s),
        )
        return cur.rowcount == 1
