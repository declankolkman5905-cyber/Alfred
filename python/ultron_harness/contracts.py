"""Strict typed contracts (Pydantic 2): every model forbids extra fields,
refuses type coercion (``"443"`` is not a port, ``True`` is not an int) and
validates canonical identity at construction, so a malformed proposal can
never reach the kernel as a well-typed object.

These models describe requests and results. They carry no authority:
constructing an ``ExecutionResult`` by hand changes nothing, because only
the native kernel can run a tool.
"""

import re
from typing import Any, List, Literal, Optional, Union

from pydantic import BaseModel, ConfigDict, Field, TypeAdapter, field_validator, model_validator

from . import canonical

try:  # Python 3.9 has Annotated in typing; keep the import explicit.
    from typing import Annotated
except ImportError:  # pragma: no cover
    from typing_extensions import Annotated  # type: ignore

_IDENTIFIER = re.compile(r"^[a-z0-9][a-z0-9._-]{0,127}$")
_HEX32 = re.compile(r"^[0-9a-f]{64}$")


class _Strict(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid", frozen=True)


def _identifier(value: str) -> str:
    if not _IDENTIFIER.match(value):
        raise ValueError("identifier must match ^[a-z0-9][a-z0-9._-]{0,127}$")
    return value


def _canonical(fn, value):
    try:
        fn(value)
    except canonical.CanonicalError as e:
        raise ValueError(e.code) from None
    return value


Port = Annotated[int, Field(ge=0, le=65535)]


class FileResource(_Strict):
    kind: Literal["file"]
    path: str

    @field_validator("path")
    @classmethod
    def check_path(cls, v: str) -> str:
        return _canonical(canonical.validate_absolute_path, v)


class NetworkResource(_Strict):
    kind: Literal["network"]
    host: str
    port: Port

    @model_validator(mode="after")
    def check_identity(self) -> "NetworkResource":
        _canonical(canonical.resource_bytes, self.model_dump())
        return self


class ProcessResource(_Strict):
    kind: Literal["process"]
    executable: str

    @field_validator("executable")
    @classmethod
    def check_executable(cls, v: str) -> str:
        return _canonical(canonical.validate_absolute_path, v)


Resource = Annotated[Union[FileResource, NetworkResource, ProcessResource], Field(discriminator="kind")]
_RESOURCE = TypeAdapter(Resource)


def parse_resource(data: Any) -> Union[FileResource, NetworkResource, ProcessResource]:
    """Validates a resource from a dict or a JSON string/bytes."""
    if isinstance(data, (str, bytes)):
        return _RESOURCE.validate_json(data)
    return _RESOURCE.validate_python(data)


class FileRead(_Strict):
    kind: Literal["file_read"]
    path: str

    @field_validator("path")
    @classmethod
    def check_path(cls, v: str) -> str:
        return _canonical(canonical.validate_absolute_path, v)


class FileWrite(_Strict):
    kind: Literal["file_write"]
    path: str
    mode: Literal["create_new", "overwrite", "append"]

    @field_validator("path")
    @classmethod
    def check_path(cls, v: str) -> str:
        return _canonical(canonical.validate_absolute_path, v)


class FileDelete(_Strict):
    kind: Literal["file_delete"]
    path: str

    @field_validator("path")
    @classmethod
    def check_path(cls, v: str) -> str:
        return _canonical(canonical.validate_absolute_path, v)


class NetworkConnect(_Strict):
    kind: Literal["network_connect"]
    host: str
    port: Port

    @model_validator(mode="after")
    def check_identity(self) -> "NetworkConnect":
        _canonical(canonical.action_bytes, self.model_dump())
        return self


class ProcessExecute(_Strict):
    kind: Literal["process_execute"]
    executable: str
    args: List[str] = Field(max_length=canonical.MAX_PROCESS_ARGS)

    @model_validator(mode="after")
    def check_identity(self) -> "ProcessExecute":
        _canonical(canonical.action_bytes, self.model_dump())
        return self


Action = Annotated[
    Union[FileRead, FileWrite, FileDelete, NetworkConnect, ProcessExecute], Field(discriminator="kind")
]
_ACTION = TypeAdapter(Action)


def parse_action(data: Any):
    """Validates an action from a dict or a JSON string/bytes."""
    if isinstance(data, (str, bytes)):
        return _ACTION.validate_json(data)
    return _ACTION.validate_python(data)


class KernelConfig(_Strict):
    """Mirrors the Rust ``KernelConfig``; serialized to the native kernel."""

    workspace_roots: List[str] = Field(min_length=1)
    trusted_owner_keys: List[str] = Field(min_length=1)
    forbidden_prefixes: List[str] = Field(default_factory=list)
    allow_process_execution: bool = False
    pdp_timeout_ms: int = Field(default=1000, ge=1, le=60_000)
    max_token_lifetime_secs: int = Field(default=3600, ge=1, le=86_400)
    builtin_file_tools: bool = False
    max_read_bytes: int = Field(default=16 << 20, ge=0)

    @field_validator("workspace_roots", "forbidden_prefixes")
    @classmethod
    def check_paths(cls, v: List[str]) -> List[str]:
        for p in v:
            _canonical(canonical.validate_absolute_path, p)
        return v

    @field_validator("trusted_owner_keys")
    @classmethod
    def check_keys(cls, v: List[str]) -> List[str]:
        for k in v:
            if not _HEX32.match(k):
                raise ValueError("owner keys are 64 lowercase hex characters")
        return v


class ExecuteRequest(_Strict):
    subject: str
    tool: str
    action: Action
    token: str = Field(max_length=4096)

    @field_validator("subject", "tool")
    @classmethod
    def check_identifiers(cls, v: str) -> str:
        return _identifier(v)


class IssueRequest(_Strict):
    subject: str
    tool: str
    action: Action
    ceiling: Literal["T0", "T1", "T2", "T3"]
    not_before: int = Field(ge=0)
    expires_at: int = Field(ge=0)

    @field_validator("subject", "tool")
    @classmethod
    def check_identifiers(cls, v: str) -> str:
        return _identifier(v)

    @model_validator(mode="after")
    def check_window(self) -> "IssueRequest":
        if self.expires_at <= self.not_before:
            raise ValueError("expires_at must be after not_before")
        return self


class ExecutionResult(_Strict):
    """What the kernel reported. A report, not a capability."""

    status: Literal["permitted", "denied", "tool_failed"]
    output: bytes = b""
    reason: Optional[str] = None

    @property
    def permitted(self) -> bool:
        return self.status == "permitted"
