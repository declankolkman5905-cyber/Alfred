"""ULTRON AI 4.1 Python harness.

Python proposes; the Rust kernel decides. Nothing in this package can
authorize an action: every tool registered here runs only when the native
kernel (Keystone + Aegis + Sentinel, in Rust) has verified a capability
token for exactly that action. If the native library is missing, the
harness refuses to run (``NativeKernelUnavailable``) instead of degrading.
"""

from .canonical import CanonicalError, action_bytes, resource_bytes, resource_hash
from .contracts import (
    Action,
    ExecuteRequest,
    ExecutionResult,
    FileDelete,
    FileRead,
    FileResource,
    FileWrite,
    IssueRequest,
    KernelConfig,
    NetworkConnect,
    NetworkResource,
    ProcessExecute,
    ProcessResource,
    Resource,
    parse_action,
    parse_resource,
)
from .executor import Kernel
from .native import (
    NativeKernelUnavailable,
    canonical_resource_native,
    chess_solve,
    generate_seed,
    issue_token,
    public_key,
)

__version__ = "4.1.0"

__all__ = [
    "Action",
    "CanonicalError",
    "ExecuteRequest",
    "ExecutionResult",
    "FileDelete",
    "FileRead",
    "FileResource",
    "FileWrite",
    "IssueRequest",
    "Kernel",
    "KernelConfig",
    "NativeKernelUnavailable",
    "NetworkConnect",
    "NetworkResource",
    "ProcessExecute",
    "ProcessResource",
    "Resource",
    "action_bytes",
    "canonical_resource_native",
    "chess_solve",
    "generate_seed",
    "issue_token",
    "parse_action",
    "parse_resource",
    "public_key",
    "resource_bytes",
    "resource_hash",
]
