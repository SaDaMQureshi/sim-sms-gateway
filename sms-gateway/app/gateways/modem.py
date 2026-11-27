"""GSM modem backend: talks AT commands over a serial port.

Works with USB 3G/4G dongles (Huawei, ZTE...), SIM800L/SIM900/A7670 modules,
or any phone that exposes a modem serial port.
"""
import re
import threading
import time

import serial

from .base import SMSGateway


def _is_gsm_safe(text: str) -> bool:
    try:
        text.encode("ascii")
        return True
    except UnicodeEncodeError:
        return False


def _ucs2(text: str) -> str:
    return text.encode("utf-16-be").hex().upper()


class GSMModem(SMSGateway):
    def __init__(self, port: str, baud: int = 115200, pin: str | None = None):
        self._lock = threading.Lock()
        self.ser = serial.Serial(port, baud, timeout=1)
        self._init_modem(pin)

    # ---------- low level ----------
    def _write(self, data: str | bytes):
        if isinstance(data, str):
            data = data.encode()
        self.ser.write(data)

    def _read_until(self, terminators: tuple[str, ...], timeout: float) -> str:
        buf, end = "", time.time() + timeout
        while time.time() < end:
            chunk = self.ser.read(self.ser.in_waiting or 1).decode(errors="ignore")
            buf += chunk
            if any(t in buf for t in terminators):
                break
        return buf

    def _cmd(self, cmd: str, timeout: float = 5) -> str:
        self.ser.reset_input_buffer()
        self._write(cmd + "\r")
        out = self._read_until(("OK", "ERROR"), timeout)
        if "ERROR" in out:
            raise RuntimeError(f"Modem error for {cmd!r}: {out.strip()}")
        return out

    def _init_modem(self, pin: str | None):
        self._cmd("AT")
        self._cmd("ATE0")  # no echo
        if "SIM PIN" in self._cmd("AT+CPIN?"):
            if not pin:
                raise RuntimeError("SIM is PIN-locked: set SIM_PIN in .env")
            self._cmd(f'AT+CPIN="{pin}"', 10)
            time.sleep(3)
        self._cmd("AT+CMGF=1")  # text mode
        self._set_charset("GSM")

    def _set_charset(self, cs: str):
        self._cmd(f'AT+CSCS="{cs}"')
        if cs == "UCS2":
            self._cmd("AT+CSMP=17,167,0,8")  # 8 = UCS2 data coding
        else:
            self._cmd("AT+CSMP=17,167,0,0")

    # ---------- public ----------
    def send(self, number: str, body: str) -> None:
        with self._lock:
            unicode_mode = not _is_gsm_safe(body)
            self._set_charset("UCS2" if unicode_mode else "GSM")
            to = _ucs2(number) if unicode_mode else number
            text = _ucs2(body) if unicode_mode else body

            self.ser.reset_input_buffer()
            self._write(f'AT+CMGS="{to}"\r')
            prompt = self._read_until((">", "ERROR"), 5)
            if ">" not in prompt:
                raise RuntimeError(f"No send prompt from modem: {prompt.strip()}")

            self._write(text.encode("ascii") + b"\x1a")  # Ctrl+Z ends the message
            out = self._read_until(("+CMGS:", "ERROR"), 40)
            if "+CMGS:" not in out:
                raise RuntimeError(f"Send failed: {out.strip() or 'timeout'}")

    def inbox(self) -> list[dict]:
        with self._lock:
            self._set_charset("GSM")
            raw = self._cmd('AT+CMGL="ALL"', 15)
        msgs = []
        pattern = re.compile(
            r'\+CMGL: (\d+),"([^"]*)","([^"]*)",[^,]*,"([^"]*)"\r?\n(.*?)(?=\r?\n\+CMGL:|\r?\nOK)',
            re.S,
        )
        for idx, state, sender, ts, text in pattern.findall(raw):
            text = text.strip()
            # Unicode SMS come back as UCS2 hex
            if re.fullmatch(r"[0-9A-F]+", text) and len(text) % 4 == 0:
                try:
                    text = bytes.fromhex(text).decode("utf-16-be")
                    sender = bytes.fromhex(sender).decode("utf-16-be")
                except Exception:
                    pass
            msgs.append({"index": int(idx), "state": state, "from": sender, "time": ts, "text": text})
        return msgs

    def status(self) -> dict:
        with self._lock:
            sig = self._cmd("AT+CSQ")
            reg = self._cmd("AT+CREG?")
        return {"ok": True, "signal": sig.strip(), "registration": reg.strip()}

    def close(self) -> None:
        self.ser.close()
