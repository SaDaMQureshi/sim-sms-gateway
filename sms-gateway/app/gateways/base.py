from abc import ABC, abstractmethod


class SMSGateway(ABC):
    @abstractmethod
    def send(self, number: str, body: str) -> None:
        """Send one SMS. Must raise an exception on failure."""

    def inbox(self) -> list[dict]:
        raise NotImplementedError("This gateway cannot read incoming SMS")

    def status(self) -> dict:
        return {"ok": True}

    def close(self) -> None:
        pass
