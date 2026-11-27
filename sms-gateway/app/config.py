from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", extra="ignore")

    api_key: str = "change-me"            # for the website / your own apps
    device_key: str = "change-me-device"  # for the Android app
    gateway: str = "device"               # device (Android app) | modem | termux

    modem_port: str = "COM3"
    modem_baud: int = 115200
    sim_pin: str | None = None

    db_path: str = "sms_gateway.db"
    send_delay_seconds: float = 3.0
    max_retries: int = 3


settings = Settings()
