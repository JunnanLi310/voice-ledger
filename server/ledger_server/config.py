from functools import lru_cache

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_prefix="LEDGER_",
        env_file=".env",
        env_file_encoding="utf-8",
        extra="ignore",
    )

    auth_token: str
    db_path: str
    host: str = "127.0.0.1"
    port: int = 8000
    mlx_model: str = "mlx-community/qwen3.5-9b-8bit"


@lru_cache(maxsize=1)
def get_settings() -> Settings:
    return Settings()
