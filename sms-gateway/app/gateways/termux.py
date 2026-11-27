"""Android backend: run this API *on the phone* inside Termux.

Setup on the phone:  pkg install python termux-api   (+ install the Termux:API app, grant SMS permission)
"""
import subprocess

from .base import SMSGateway


class TermuxGateway(SMSGateway):
    def send(self, number: str, body: str) -> None:
        r = subprocess.run(
            ["termux-sms-send", "-n", number, body],
            capture_output=True, text=True, timeout=30,
        )
        if r.returncode != 0:
            raise RuntimeError(r.stderr.strip() or "termux-sms-send failed")

    def inbox(self) -> list[dict]:
        import json
        r = subprocess.run(
            ["termux-sms-list", "-l", "50"], capture_output=True, text=True, timeout=30
        )
        if r.returncode != 0:
            raise RuntimeError(r.stderr.strip())
        return json.loads(r.stdout or "[]")
