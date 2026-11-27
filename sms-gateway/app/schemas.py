import re
from pydantic import BaseModel, Field, field_validator


class SendRequest(BaseModel):
    to: str = Field(..., examples=["+923001234567"])
    message: str = Field(..., min_length=1, max_length=1000)

    @field_validator("to")
    @classmethod
    def valid_number(cls, v: str) -> str:
        v = re.sub(r"[\s\-()]", "", v)
        if not re.fullmatch(r"\+?\d{7,15}", v):
            raise ValueError("Invalid phone number (use international format, e.g. +923001234567)")
        return v


class SendResponse(BaseModel):
    id: int
    status: str
