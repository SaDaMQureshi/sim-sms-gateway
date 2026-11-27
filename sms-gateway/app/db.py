import sqlite3
import threading
from datetime import datetime, timedelta, timezone

from .config import settings

_lock = threading.Lock()
_conn = sqlite3.connect(settings.db_path, check_same_thread=False)
_conn.row_factory = sqlite3.Row

_conn.execute(
    """
    CREATE TABLE IF NOT EXISTS messages (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        to_number TEXT NOT NULL,
        body TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'queued',   -- queued | sending | sent | failed
        error TEXT,
        attempts INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        sent_at TEXT,
        claimed_at TEXT
    )
    """
)
try:
    _conn.execute("ALTER TABLE messages ADD COLUMN claimed_at TEXT")
except sqlite3.OperationalError:
    pass  # column already exists
_conn.commit()


def _now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def add_message(to_number: str, body: str) -> int:
    with _lock:
        cur = _conn.execute(
            "INSERT INTO messages (to_number, body, created_at) VALUES (?, ?, ?)",
            (to_number, body, _now()),
        )
        _conn.commit()
        return cur.lastrowid


def get_message(msg_id: int):
    with _lock:
        row = _conn.execute("SELECT * FROM messages WHERE id = ?", (msg_id,)).fetchone()
    return dict(row) if row else None


def list_messages(limit: int = 50, status: str | None = None):
    q, args = "SELECT * FROM messages", []
    if status:
        q += " WHERE status = ?"
        args.append(status)
    q += " ORDER BY id DESC LIMIT ?"
    args.append(limit)
    with _lock:
        return [dict(r) for r in _conn.execute(q, args).fetchall()]


def next_queued():
    with _lock:
        row = _conn.execute(
            "SELECT * FROM messages WHERE status = 'queued' ORDER BY id LIMIT 1"
        ).fetchone()
    return dict(row) if row else None


def mark_sent(msg_id: int):
    with _lock:
        _conn.execute(
            "UPDATE messages SET status='sent', attempts=attempts+1, error=NULL, sent_at=? WHERE id=?",
            (_now(), msg_id),
        )
        _conn.commit()


def mark_failed(msg_id: int, error: str, max_retries: int):
    with _lock:
        _conn.execute(
            """UPDATE messages
               SET attempts = attempts + 1,
                   error = ?,
                   status = CASE WHEN attempts + 1 >= ? THEN 'failed' ELSE 'queued' END
               WHERE id = ?""",
            (error, max_retries, msg_id),
        )
        _conn.commit()


def claim_pending(limit: int = 5, stale_seconds: int = 120):
    """Hand queued messages to the phone. Anything claimed but never reported back
    (phone died / lost internet) goes back to the queue after stale_seconds."""
    cutoff = (datetime.now(timezone.utc) - timedelta(seconds=stale_seconds)).isoformat(timespec="seconds")
    with _lock:
        _conn.execute(
            "UPDATE messages SET status='queued' WHERE status='sending' AND claimed_at < ?", (cutoff,)
        )
        rows = _conn.execute(
            "SELECT * FROM messages WHERE status='queued' ORDER BY id LIMIT ?", (limit,)
        ).fetchall()
        now = _now()
        for r in rows:
            _conn.execute("UPDATE messages SET status='sending', claimed_at=? WHERE id=?", (now, r["id"]))
        _conn.commit()
    return [dict(r) for r in rows]
