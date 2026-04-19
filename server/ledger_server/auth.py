import hmac

from fastapi import Header, HTTPException, status

from .config import get_settings


def require_auth(x_auth_token: str | None = Header(default=None)) -> None:
    settings = get_settings()
    expected = settings.auth_token
    if x_auth_token is None or not hmac.compare_digest(x_auth_token, expected):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="invalid or missing X-Auth-Token",
        )
