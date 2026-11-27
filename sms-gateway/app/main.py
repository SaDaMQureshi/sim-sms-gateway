import secrets
import threading
import time
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import Depends, FastAPI, Header, HTTPException, Query
from fastapi.responses import FileResponse
from pydantic import BaseModel

from . import db
from .config import settings
from .schemas import SendRequest, SendResponse

gateway = None                      # only used for modem / termux modes
stop_event = threading.Event()
device = {"last_seen": None}        # updated every time the phone polls
STATIC = Path(__file__).parent / "static"


def build_gateway():
    if settings.gateway == "termux":
        from .gateways.termux import TermuxGateway
        return TermuxGateway()
    from .gateways.modem import GSMModem
    return GSMModem(settings.modem_port, settings.modem_baud, settings.sim_pin)


def worker_loop():
    while not stop_event.is_set():
        msg = db.next_queued()
        if not msg:
            stop_event.wait(1)
            continue
        try:
            gateway.send(msg["to_number"], msg["body"])
            db.mark_sent(msg["id"])
        except Exception as e:  # noqa: BLE001
            db.mark_failed(msg["id"], str(e), settings.max_retries)
        stop_event.wait(settings.send_delay_seconds)


@asynccontextmanager
async def lifespan(app: FastAPI):
    global gateway
    t = None
    if settings.gateway in ("modem", "termux"):
        gateway = build_gateway()
        t = threading.Thread(target=worker_loop, daemon=True)
        t.start()
    yield
    stop_event.set()
    if t:
        t.join(timeout=5)
    if gateway:
        gateway.close()


app = FastAPI(title="SIM SMS Gateway", version="2.0.0", lifespan=lifespan)


def require_key(x_api_key: str = Header(...)):
    if not secrets.compare_digest(x_api_key, settings.api_key):
        raise HTTPException(status_code=401, detail="Invalid API key")


def require_device(x_device_key: str = Header(...)):
    if not secrets.compare_digest(x_device_key, settings.device_key):
        raise HTTPException(status_code=401, detail="Invalid device key")


# ---------- website ----------
@app.get("/", include_in_schema=False)
def dashboard():
    return FileResponse(STATIC / "index.html")


@app.get("/config", include_in_schema=False)
def web_config(request):
    # Only reveal the API key to browsers on the same machine as the server.
    host = request.client.host if request.client else ""
    if host in ("127.0.0.1", "::1", "localhost"):
        return {"api_key": settings.api_key}
    raise HTTPException(status_code=403, detail="Forbidden")


# ---------- public API (website / your apps) ----------
@app.post("/sms/send", response_model=SendResponse, dependencies=[Depends(require_key)])
def send_sms(req: SendRequest):
    return {"id": db.add_message(req.to, req.message), "status": "queued"}


@app.get("/sms/{msg_id}", dependencies=[Depends(require_key)])
def get_sms(msg_id: int):
    msg = db.get_message(msg_id)
    if not msg:
        raise HTTPException(status_code=404, detail="Message not found")
    return msg


@app.get("/sms", dependencies=[Depends(require_key)])
def list_sms(limit: int = Query(50, le=500), status: str | None = None):
    return db.list_messages(limit, status)


@app.get("/device/status", dependencies=[Depends(require_key)])
def device_status():
    seen = device["last_seen"]
    age = None if seen is None else round(time.time() - seen, 1)
    return {"mode": settings.gateway, "online": age is not None and age < 20, "last_seen_seconds_ago": age}


@app.get("/inbox", dependencies=[Depends(require_key)])
def inbox():
    if gateway is None:
        raise HTTPException(status_code=501, detail="Inbox is not available in device mode")
    try:
        return gateway.inbox()
    except NotImplementedError as e:
        raise HTTPException(status_code=501, detail=str(e))


@app.get("/health")
def health():
    return {"ok": True, "mode": settings.gateway}


# ---------- endpoints used by the Android app ----------
class DeviceReport(BaseModel):
    id: int
    ok: bool
    error: str | None = None


@app.get("/device/pending", dependencies=[Depends(require_device)])
def device_pending(limit: int = Query(5, ge=1, le=20)):
    device["last_seen"] = time.time()
    return [{"id": m["id"], "to": m["to_number"], "message": m["body"]} for m in db.claim_pending(limit)]


@app.post("/device/report", dependencies=[Depends(require_device)])
def device_report(r: DeviceReport):
    device["last_seen"] = time.time()
    if r.ok:
        db.mark_sent(r.id)
    else:
        db.mark_failed(r.id, r.error or "unknown error", settings.max_retries)
    return {"ok": True}
