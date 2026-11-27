# sim-sms-gateway

Send SMS from any web browser or your own backend through an Android phone's SIM — no SMS gateway hardware or modem required.

```
Website / your app --X-API-Key--> FastAPI server <--X-Device-Key-- Android app --> phone SIM
```

The server queues outgoing messages. The Flutter app on your phone polls it every few seconds, sends each message with the phone's own SIM, and reports the result back.

## Repository layout

| Folder | What it is |
|---|---|
| `sms-gateway/` | FastAPI backend + web dashboard + REST API + SQLite queue |
| `sms_gateway_app/` | Flutter Android app that acts as the sending device |

## Features

- **Web dashboard** to send and track messages
- **REST API** for integrating SMS sending into your own apps/backends
- **Real SIM delivery** — messages go out from the phone's actual number
- **Delivery tracking** — `queued / sent / failed` status per message
- **API-key auth** for the website/API and a separate device key for the phone app
- **Optional modem/Termux modes** on the server side

## Quick start

1. **Server** — see `sms-gateway/README.md`:
   ```bash
   cd sms-gateway
   python -m venv venv && venv\Scripts\activate   # Linux/Mac: source venv/bin/activate
   pip install -r requirements.txt
   copy .env.example .env                          # set API_KEY and DEVICE_KEY
   uvicorn app.main:app --host 0.0.0.0 --port 8000
   ```

2. **Android app** — see `sms_gateway_app/README.md` (Flutter): enter the server URL + `DEVICE_KEY`, tap **Start gateway**, allow the SMS permission, and set battery to Unrestricted.

3. **Send an SMS**:
   ```bash
   curl -X POST http://localhost:8000/sms/send \
     -H "X-API-Key: YOUR_API_KEY" \
     -H "Content-Type: application/json" \
     -d '{"to": "+923001234567", "message": "Hello"}'
   ```

Interactive API docs are available at `http://localhost:8000/docs` once the server is running.

## Tech stack

- **Backend:** Python, FastAPI, SQLite
- **Frontend:** plain HTML/JS dashboard served by FastAPI
- **Mobile:** Flutter (Android), polls server and sends via the SIM

## Notes

- Don't send bulk SMS from a personal SIM — operators block it. The app waits between messages automatically.
- Use HTTPS (VPS/tunnel) and strong keys if the server is reachable from the internet.
- Sideloaded APK is fine for personal use; Google Play restricts apps that request SMS permissions.
