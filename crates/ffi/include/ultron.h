/*
 * ultron.h - C interface to the ULTRON AI 4.1 kernel.
 *
 * Used by the iPhone app (Swift imports this header through the UltronFFI
 * module in the XCFramework) and by the Python harness (ctypes).
 *
 * Conventions
 *  - Every function returns a status code (ULTRON_*) unless noted.
 *  - Buffers returned through (out, out_len) are owned by the library:
 *    release each with ultron_bytes_free(out, out_len), exactly once.
 *    On ULTRON_DENIED, out holds the deny reason code (UTF-8), for example
 *    "token_already_used". On ULTRON_TOOL_FAILED, out holds the message.
 *  - All functions may be called from any thread, except that
 *    ultron_kernel_free must not race with any other call on that kernel.
 *  - JSON documents are strict: unknown fields are rejected.
 *
 * Tool callbacks
 *  - A callback runs only after the kernel holds a valid, single-use permit
 *    for exactly the requested action. It receives the invocation as JSON
 *    (tool, subject, action, tier, request_id, decision_id, token_id) and
 *    the caller's input bytes; both are valid only during the call.
 *  - It writes its result with ultron_output_write(output, ...) and returns
 *    0 for success or non-zero for failure (output then holds a message).
 *  - It must not unwind (no C++ exceptions or Rust panics through it), must
 *    tolerate concurrent calls, and `context` must remain valid and usable
 *    from any thread until the kernel is freed. The kernel never reads
 *    `context`; it only passes it back.
 *  - The tool must act only on the action in the invocation JSON.
 */
#ifndef ULTRON_H
#define ULTRON_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define ULTRON_OK 0
#define ULTRON_DENIED 1
#define ULTRON_TOOL_FAILED 2
#define ULTRON_INVALID_ARGUMENT 3
#define ULTRON_INTERNAL_ERROR 4
#define ULTRON_ALREADY_EXISTS 5
#define ULTRON_LIMIT_EXCEEDED 6

typedef struct UltronKernel UltronKernel;
typedef struct UltronOutput UltronOutput;

typedef int32_t (*UltronToolFn)(void *context,
                                const uint8_t *invocation_json, size_t invocation_len,
                                const uint8_t *input, size_t input_len,
                                UltronOutput *output);

/* Static NUL-terminated version string. Never free it. */
const char *ultron_version(void);

/* Kernel configuration JSON:
 * {"workspace_roots": ["/abs/dir"], "trusted_owner_keys": ["<64 hex>"],
 *  "forbidden_prefixes": [], "allow_process_execution": false,
 *  "pdp_timeout_ms": 1000, "max_token_lifetime_secs": 3600,
 *  "builtin_file_tools": false, "max_read_bytes": 16777216}
 * Returns NULL on failure; if error_out is non-NULL it receives a message. */
UltronKernel *ultron_kernel_new(const uint8_t *config_json, size_t config_len,
                                uint8_t **error_out, size_t *error_len);
void ultron_kernel_free(UltronKernel *kernel);

/* name: lowercase identifier such as "net.fetch". Names are unique. */
int32_t ultron_register_tool(const UltronKernel *kernel, const char *name,
                             UltronToolFn callback, void *context);
int32_t ultron_output_write(UltronOutput *output, const uint8_t *data, size_t len);

/* request JSON: {"subject": "...", "tool": "...", "action": {...},
 *                "token": "<capability token, base64url>"}
 * action: {"kind":"file_read","path":"/abs"} | {"kind":"file_write",
 * "path":"/abs","mode":"create_new|overwrite|append"} | {"kind":
 * "file_delete","path":"/abs"} | {"kind":"network_connect","host":"a.b",
 * "port":443} | {"kind":"process_execute","executable":"/abs","args":[]} */
int32_t ultron_execute(const UltronKernel *kernel,
                       const uint8_t *request_json, size_t request_len,
                       const uint8_t *input, size_t input_len,
                       uint8_t **out, size_t *out_len);

/* Preview only: authorizes nothing. */
int32_t ultron_classify(const UltronKernel *kernel,
                        const uint8_t *action_json, size_t action_len,
                        uint8_t **out, size_t *out_len);
int32_t ultron_revoke_token(const UltronKernel *kernel, const uint8_t *token, size_t token_len);

/* Canonical identity bytes of a resource JSON ({"kind":"file","path":...}). */
int32_t ultron_canonical_resource(const uint8_t *resource_json, size_t resource_len,
                                  uint8_t **out, size_t *out_len);

/* Owner keys. On iPhone keep the seed in the Keychain behind Face ID and
 * pass it only for the duration of a call; the library wipes its copy. */
int32_t ultron_generate_seed(uint8_t seed_out[32]);
int32_t ultron_public_key(const uint8_t seed[32], uint8_t public_key_out[32]);
/* request JSON: {"subject","tool","action","ceiling":"T0".."T3",
 *                "not_before": unix_s, "expires_at": unix_s} */
int32_t ultron_issue_token(const uint8_t seed[32],
                           const uint8_t *request_json, size_t request_len,
                           uint8_t **out, size_t *out_len);

/* Forced-mate search for a FEN position (pure computation, no permit).
 * max_moves is capped at 10. Result JSON: outcome ("mate", "no_mate",
 * "unknown", "already_checkmate", "stalemate"), moves, method,
 * line_uci, line_san, nodes, notes, fen. */
int32_t ultron_chess_solve(const uint8_t *fen, size_t fen_len, uint8_t max_moves,
                           uint64_t node_budget, uint8_t **out, size_t *out_len);

void ultron_bytes_free(uint8_t *ptr, size_t len);

#ifdef __cplusplus
}
#endif

#endif /* ULTRON_H */
