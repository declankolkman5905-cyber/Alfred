"""Client authentication helpers."""

import secrets

from fastapi import Header, HTTPException, Request, status


def resolve_client_id(token: str, api_keys: dict[str, str]) -> str | None:
    """Resolve a bearer token to its configured client identity."""
    if not token.isascii():
        return None
    for client_id, expected in api_keys.items():
        if secrets.compare_digest(token, expected):
            return client_id
    return None


async def require_client(
    request: Request,
    authorization: str | None = Header(default=None),
) -> str:
    """Require a configured bearer key and return the authenticated client ID."""
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="A valid bearer token is required.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    token = authorization.removeprefix("Bearer ").strip()
    if not token or not token.isascii() or len(token) < 32 or len(token) > 512:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Invalid credentials.")

    try:
        api_keys = request.app.state.settings.client_api_keys
    except ValueError:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Client authentication is not configured correctly.",
        ) from None

    client_id = resolve_client_id(token, api_keys)
    if client_id is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid credentials.",
            headers={"WWW-Authenticate": "Bearer"},
        )
    return client_id
