"""Client authentication and lightweight in-process rate limiting helpers."""

import math
import secrets
import threading
import time
from collections.abc import Callable

from fastapi import Header, HTTPException, Request, status


class ClientRateLimiter:
    """Fixed-window per-client request limiter kept in process memory.

    A limit of zero disables limiting. Counters are per worker process, so a
    multi-worker deployment should also enforce limits at its reverse proxy.
    """

    def __init__(
        self,
        limit_per_minute: int,
        *,
        window_seconds: float = 60.0,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self._limit = limit_per_minute
        self._window = window_seconds
        self._clock = clock
        self._windows: dict[str, tuple[float, int]] = {}
        self._lock = threading.Lock()

    def check(self, client_id: str) -> tuple[bool, int]:
        """Return (allowed, retry_after_seconds) for one request from a client."""
        if self._limit <= 0:
            return True, 0
        now = self._clock()
        with self._lock:
            window_start, count = self._windows.get(client_id, (now, 0))
            if now - window_start >= self._window:
                window_start, count = now, 0
            count += 1
            self._windows[client_id] = (window_start, count)
        if count <= self._limit:
            return True, 0
        retry_after = max(1, math.ceil(self._window - (now - window_start)))
        return False, retry_after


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

    limiter = getattr(request.app.state, "rate_limiter", None)
    if limiter is not None:
        allowed, retry_after = limiter.check(client_id)
        if not allowed:
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail="Too many requests. Try again later.",
                headers={"Retry-After": str(retry_after)},
            )
    return client_id


def resolve_owner_user_id(
    *,
    client_app: str,
    supplied_user_id: str,
    client_user_ids: dict[str, str],
) -> str:
    """Return the owner user ID bound to the authenticated client.

    The bearer key authenticates the client application. The application may
    act only for the owner user ID configured for that client, so a supplied
    value that differs is rejected before any storage or provider budget is
    touched.
    """
    bound_user_id = client_user_ids.get(client_app)
    if bound_user_id is None:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Client identity is not bound to an owner user ID.",
        )
    if not secrets.compare_digest(supplied_user_id, bound_user_id):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="The supplied user_id is not allowed for this client.",
        )
    return bound_user_id
