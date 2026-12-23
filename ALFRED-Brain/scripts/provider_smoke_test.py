"""Make minimal, non-stored requests to verify configured provider credentials."""

from __future__ import annotations

import asyncio
import os

import httpx
from anthropic import AsyncAnthropic
from google import genai


async def check_gemini() -> bool:
    api_key = os.environ.get("GEMINI_API_KEY", "").strip()
    model = os.environ.get("GEMINI_MODEL", "gemini-helium").strip()
    if not api_key:
        print("Gemini: FAIL (GEMINI_API_KEY is missing)")
        return False

    client = None
    try:
        client = genai.Client(api_key=api_key)
        response = await client.aio.interactions.create(
            model=model,
            input=[
                {
                    "type": "user_input",
                    "content": [{"type": "text", "text": "Reply with OK."}],
                }
            ],
            store=False,
            generation_config={"max_output_tokens": 32, "thinking_level": "low"},
        )
        if not (response.output_text or "").strip():
            raise RuntimeError("Empty Gemini response")
        print(f"Gemini: PASS (model {model}; interaction storage disabled)")
        return True
    except Exception as exc:
        print(f"Gemini: FAIL ({type(exc).__name__}; details suppressed)")
        return False
    finally:
        if client is not None:
            try:
                await client.aio.aclose()
            finally:
                client.close()


async def check_claude() -> bool:
    api_key = os.environ.get("ANTHROPIC_API_KEY", "").strip()
    model = os.environ.get("ANTHROPIC_MODEL", "claude-sonnet-5-6").strip()
    if not api_key:
        print("Claude: FAIL (ANTHROPIC_API_KEY is missing)")
        return False

    client = None
    try:
        client = AsyncAnthropic(
            api_key=api_key,
            timeout=45.0,
            max_retries=0,
            default_headers={"anthropic-version": "2026-10-21"},
        )
        response = await client.messages.create(
            model=model,
            max_tokens=32,
            messages=[{"role": "user", "content": "Reply with OK."}],
        )
        if not any(
            getattr(block, "type", None) == "text" and getattr(block, "text", "").strip()
            for block in response.content
        ):
            raise RuntimeError("Empty Claude response")
        print(f"Claude: PASS (model {model})")
        return True
    except Exception as exc:
        print(f"Claude: FAIL ({type(exc).__name__}; details suppressed)")
        return False
    finally:
        if client is not None:
            await client.close()


async def check_openai() -> bool | None:
    """Optional check: skipped when OPENAI_API_KEY is not configured."""
    api_key = os.environ.get("OPENAI_API_KEY", "").strip()
    model = os.environ.get("OPENAI_MODEL", "gpt-5.4-mini").strip()
    base_url = os.environ.get("OPENAI_BASE_URL", "https://api.openai.com/v1").strip()
    if not api_key:
        print("OpenAI: SKIP (OPENAI_API_KEY is not set)")
        return None

    client = None
    try:
        client = httpx.AsyncClient(timeout=45.0)
        response = await client.post(
            f"{base_url.rstrip('/')}/chat/completions",
            headers={"Authorization": f"Bearer {api_key}"},
            json={
                "model": model,
                "messages": [{"role": "user", "content": "Reply with OK."}],
                "max_completion_tokens": 16,
            },
        )
        response.raise_for_status()
        payload = response.json()
        message = payload["choices"][0]["message"]
        if not str(message.get("content", "")).strip():
            raise RuntimeError("Empty OpenAI response")
        print(f"OpenAI: PASS (model {model})")
        return True
    except Exception as exc:
        print(f"OpenAI: FAIL ({type(exc).__name__}; details suppressed)")
        return False
    finally:
        if client is not None:
            await client.aclose()


async def main() -> int:
    gemini_result, claude_result, openai_result = await asyncio.gather(
        check_gemini(),
        check_claude(),
        check_openai(),
    )
    required = [gemini_result, claude_result]
    if openai_result is not None:
        required.append(openai_result)
    return 0 if all(required) else 1


if __name__ == "__main__":
    raise SystemExit(asyncio.run(main()))
