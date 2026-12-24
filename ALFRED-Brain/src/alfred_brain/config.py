"""Environment-backed service settings."""
from functools import lru_cache
import ipaddress
import json
import re
from typing import Any, Literal
from urllib.parse import urlparse

from pydantic import AliasChoices, Field, SecretStr, field_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

from alfred_brain.schemas import USER_ID_PATTERN


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        extra="ignore",
        case_sensitive=False,
    )

    app_name: str = "ALFRED Brain"
    gemini_api_key: SecretStr | None = None
    gemini_model: str = "gemini-helium"
    anthropic_api_key: SecretStr | None = None
    anthropic_model: str = "claude-sonnet-5-6"
    openai_api_key: SecretStr | None = None
    openai_model: str = "gpt-5.4-mini"
    openai_base_url: str = "https://api.openai.com/v1"
    openai_timeout_seconds: float = Field(default=60.0, ge=1.0, le=600.0)
    openai_enabled: bool = False
    default_provider: Literal["auto", "local", "gemini", "claude", "openai"] = "auto"
    gemini_enabled: bool = False
    anthropic_enabled: bool = False
    local_provider_backend: Literal["ollama", "llama_cpp"] = "ollama"
    ollama_base_url: str = "http://127.0.0.1:11434"
    ollama_model: str = "qwen3:0.6b"
    ollama_timeout_seconds: float = Field(default=120.0, ge=1.0, le=600.0)
    llama_cpp_model_path: str = "./models/Qwen3-0.6B-Q4_K_M.gguf"
    llama_cpp_n_ctx: int = Field(default=4096, ge=512, le=32768)
    llama_cpp_n_threads: int = Field(default=4, ge=1, le=64)
    claude_collaboration_enabled: bool = False
    api_keys_json: SecretStr = Field(
        default="{}",
        validation_alias=AliasChoices("ALFRED_API_KEYS_JSON", "api_keys_json"),
    )
    client_user_ids_json: SecretStr = Field(
        default="{}",
        validation_alias=AliasChoices(
            "ALFRED_CLIENT_USER_IDS_JSON", "client_user_ids_json"
        ),
    )
    database_path: str = "./data/alfred.db"
    max_context_messages: int = Field(default=12, ge=0, le=100)
    max_context_memories: int = Field(default=12, ge=0, le=50)
    max_output_tokens: int = Field(default=1200, ge=1, le=8192)
    agent_max_tool_calls: int = Field(default=2, ge=0, le=3)
    rate_limit_per_minute: int = Field(default=120, ge=0, le=100000)
    gemini_monthly_request_limit: int = Field(default=0, ge=0, le=10000)
    anthropic_monthly_request_limit: int = Field(default=0, ge=0, le=10000)
    openai_monthly_request_limit: int = Field(default=0, ge=0, le=10000)

    @field_validator("gemini_api_key", "anthropic_api_key", "openai_api_key", mode="before")
    @classmethod
    def empty_provider_key_is_unset(cls, value: Any) -> Any:
        if isinstance(value, str) and not value.strip():
            return None
        return value

    @property
    def client_api_keys(self) -> dict[str, str]:
        """Return the configured client-name -> secret map."""
        try:
            data: Any = json.loads(self.api_keys_json.get_secret_value())
        except json.JSONDecodeError as exc:
            raise ValueError("ALFRED_API_KEYS_JSON must contain a JSON object.") from exc

        if not isinstance(data, dict):
            raise ValueError("ALFRED_API_KEYS_JSON must contain a JSON object.")

        parsed: dict[str, str] = {}
        for client, secret in data.items():
            if not isinstance(client, str) or not isinstance(secret, str):
                raise ValueError("Each API key entry must map a client name to a string secret.")
            if client not in {"alfred", "jarvis", "ultron"}:
                raise ValueError("Client names must be one of: alfred, jarvis, ultron.")
            if (
                not client
                or len(secret) < 32
                or not secret.isascii()
                or not secret.isprintable()
                or any(character.isspace() for character in secret)
            ):
                raise ValueError(
                    "Client names must be non-empty and API keys must be at least "
                    "32 printable ASCII characters without whitespace."
                )
            parsed[client] = secret

        if len(set(parsed.values())) != len(parsed):
            raise ValueError("Each client application must use a unique API key.")
        return parsed

    @property
    def client_user_ids(self) -> dict[str, str]:
        """Return the configured client-name -> owner user ID binding map."""
        try:
            data: Any = json.loads(self.client_user_ids_json.get_secret_value())
        except json.JSONDecodeError as exc:
            raise ValueError("ALFRED_CLIENT_USER_IDS_JSON must contain a JSON object.") from exc

        if not isinstance(data, dict):
            raise ValueError("ALFRED_CLIENT_USER_IDS_JSON must contain a JSON object.")

        parsed: dict[str, str] = {}
        for client, user_id in data.items():
            if not isinstance(client, str) or not isinstance(user_id, str):
                raise ValueError(
                    "Each owner binding must map a client name to a string user ID."
                )
            if client not in {"alfred", "jarvis", "ultron"}:
                raise ValueError("Client names must be one of: alfred, jarvis, ultron.")
            if not 1 <= len(user_id) <= 128 or not re.fullmatch(USER_ID_PATTERN, user_id):
                raise ValueError(
                    "Owner user IDs must be 1 to 128 characters from letters, digits, "
                    "and . _ : @ / - with no spaces."
                )
            if "@" in user_id:
                raise ValueError("Owner user IDs must not be email addresses or contain @.")
            parsed[client] = user_id
        return parsed

    def validate_runtime(self) -> None:
        """Fail startup when client authentication or a pinned provider is misconfigured."""
        api_keys = self.client_api_keys
        if not api_keys:
            raise ValueError(
                "ALFRED_API_KEYS_JSON must configure at least one client key before startup."
            )

        owner_bindings = self.client_user_ids
        unbound = sorted(set(api_keys) - set(owner_bindings))
        if unbound:
            raise ValueError(
                "ALFRED_CLIENT_USER_IDS_JSON must bind every configured client key to one "
                f"owner user ID: {', '.join(unbound)}."
            )
        orphaned = sorted(set(owner_bindings) - set(api_keys))
        if orphaned:
            raise ValueError(
                "ALFRED_CLIENT_USER_IDS_JSON names clients without a configured API key: "
                f"{', '.join(orphaned)}."
            )

        if self.local_provider_backend == "ollama":
            parsed = urlparse(self.ollama_base_url)
            hostname = parsed.hostname
            if parsed.scheme not in {"http", "https"} or not hostname:
                raise ValueError("OLLAMA_BASE_URL must be a valid local http(s) URL.")
            try:
                is_loopback = hostname == "localhost" or ipaddress.ip_address(hostname).is_loopback
            except ValueError:
                is_loopback = False
            if not is_loopback or parsed.username or parsed.password:
                raise ValueError(
                    "OLLAMA_BASE_URL must point to localhost or a loopback IP address. "
                    "Remote Ollama endpoints are disabled by default to prevent unexpected "
                    "network use or external service costs."
                )

        if self.gemini_enabled and not self.gemini_api_key:
            raise ValueError("GEMINI_API_KEY is required when GEMINI_ENABLED=true.")
        if self.anthropic_enabled and not self.anthropic_api_key:
            raise ValueError("ANTHROPIC_API_KEY is required when ANTHROPIC_ENABLED=true.")
        if self.openai_enabled and not self.openai_api_key:
            raise ValueError("OPENAI_API_KEY is required when OPENAI_ENABLED=true.")
        if self.default_provider == "gemini" and not self.gemini_enabled:
            raise ValueError("GEMINI_ENABLED=true is required when DEFAULT_PROVIDER=gemini.")
        if self.default_provider == "claude" and not self.anthropic_enabled:
            raise ValueError("ANTHROPIC_ENABLED=true is required when DEFAULT_PROVIDER=claude.")
        if self.default_provider == "openai" and not self.openai_enabled:
            raise ValueError("OPENAI_ENABLED=true is required when DEFAULT_PROVIDER=openai.")
        self._validate_openai_base_url()
        if self.claude_collaboration_enabled and not self.anthropic_enabled:
            raise ValueError(
                "ANTHROPIC_ENABLED=true is required when CLAUDE_COLLABORATION_ENABLED=true."
            )
        if self.gemini_enabled and self.gemini_monthly_request_limit == 0:
            raise ValueError(
                "GEMINI_MONTHLY_REQUEST_LIMIT must be above zero when Gemini is enabled."
            )
        if self.anthropic_enabled and self.anthropic_monthly_request_limit == 0:
            raise ValueError(
                "ANTHROPIC_MONTHLY_REQUEST_LIMIT must be above zero when Anthropic is enabled."
            )
        if self.openai_enabled and self.openai_monthly_request_limit == 0:
            raise ValueError(
                "OPENAI_MONTHLY_REQUEST_LIMIT must be above zero when OpenAI is enabled."
            )

    def _validate_openai_base_url(self) -> None:
        """Allow only HTTPS, or plain HTTP for a loopback test or proxy endpoint."""
        parsed = urlparse(self.openai_base_url)
        hostname = parsed.hostname
        if not hostname or parsed.username or parsed.password or parsed.query or parsed.fragment:
            raise ValueError("OPENAI_BASE_URL must be a plain API base URL without credentials.")
        if parsed.scheme == "https":
            return
        try:
            is_loopback = hostname == "localhost" or ipaddress.ip_address(hostname).is_loopback
        except ValueError:
            is_loopback = False
        if parsed.scheme != "http" or not is_loopback:
            raise ValueError(
                "OPENAI_BASE_URL must use https, or http only for localhost or a loopback IP."
            )


@lru_cache(maxsize=1)
def get_settings() -> Settings:
    return Settings()
