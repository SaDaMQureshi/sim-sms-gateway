# SIM SMS Gateway: phone app + website + FastAPI server

```
 Website (browser) --X-API-Key--> FastAPI server <--X-Device-Key-- Android app --> your SIM
```
You send an SMS from the website (or any app). The server queues it. The Android app on your
phone checks the server every 5 seconds, sends the SMS with the phone's own SIM, and reports back.

## 1. Server (PC, VPS or Termux)

**Install:**
```bash
python -m venv venv
venv\Scripts\activate      # Linux/Mac: source venv/bin/activate
pip install -r requirements.txt
copy .env.example .env      # set API_KEY and DEVICE_KEY (two different random strings)
```

**Run:**
```bash
uvicorn app.main:app --host 0.0.0.0 --port 8000
```
If `uvicorn` is not recognized (virtualenv not activated, or Scripts folder not on PATH), run it as a module instead:
```bash
python -m uvicorn app.main:app --host 0.0.0.0 --port 8000
```
Open http://localhost:8000 for the website. API docs: /docs.
The phone must be able to reach the server: same Wi-Fi (http://PC-IP:8000, allow port 8000 in Windows Firewall),
or a VPS, or a tunnel (cloudflared / ngrok) if the server is at home and the phone is on mobile data.

## 2. Android app (Flutter)
```bash
flutter create sms_gateway_app
cd sms_gateway_app
# copy android_app/lib/main.dart over lib/main.dart
# add the dependencies from android_app/pubspec_dependencies.txt
# apply android_app/AndroidManifest_changes.xml
flutter run            # phone connected by USB, or: flutter build apk --release
```
Open the app, enter the server URL + DEVICE_KEY, tap **Start gateway**, and allow the SMS permission.
Then Settings > Apps > SMS Gateway > Battery > Unrestricted so Android doesn't kill it.

## 3. API (use it from your own backend / apps)

All endpoints need the `X-API-Key` header set to `API_KEY` from `.env`.
Interactive docs: http://localhost:8000/docs

**Send an SMS** (queued, then sent by the phone app):
```bash
curl -X POST http://localhost:8000/sms/send \
  -H "X-API-Key: YOUR_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{"to": "+923001234567", "message": "Hello"}'
# -> {"id": 5, "status": "queued"}
```

**Check a message status:** `GET /sms/{id}` → `queued | sent | failed`
**List messages:** `GET /sms?limit=50&status=sent`
**Device status:** `GET /device/status` → whether the phone app is online
**Health check:** `GET /health` (no auth)

Python example:
```python
import requests

requests.post(
    "http://localhost:8000/sms/send",
    headers={"X-API-Key": "YOUR_API_KEY"},
    json={"to": "+923001234567", "message": "Hello from backend"},
)
```

Note: messages are limited to 1000 characters. SMS parts are ~160 chars each —
the Android app must split long messages into concatenated parts or they won't arrive.

## Notes
- Old modes still work: `GATEWAY=modem` (USB modem) or `GATEWAY=termux`.
- Don't send bulk SMS from a personal SIM (operators block it). The app waits 3 s between messages.
- Use HTTPS (VPS/tunnel) and strong keys if the server is reachable from the internet.
- Sideloaded APK is fine for personal use. Google Play restricts apps that request SMS permissions.
