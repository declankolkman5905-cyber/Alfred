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
 *  "builtin_file_tools": false, "max_read_bytes": 16777216,
 *  "token_state_path": "/canonical/private/ULTRON/token-state.bin"}
 * token_state_path is optional. Its parent directory must already exist,
 * be canonical and symlink-free, and have mode 0700. When set, the whole
 * parent directory is automatically forbidden to agent file/process tools.
 * The journal stores token IDs and expiries only, never bearer tokens or keys.
 * Omit it only when volatile replay/revocation state is acceptable.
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

/* Same search, from a JSON request: {"fen": string (required),
 * "max_moves": 1..10 (default 5), "node_budget": >= 1 (default 2000000),
 * "time_limit_ms": 1..120000 (default 20000)}. Unknown fields, wrong types
 * and out-of-range values return ULTRON_INVALID_ARGUMENT. The search stops
 * at the time limit and then reports "unknown" with the note "stopped at the
 * time limit". Result JSON as for ultron_chess_solve, plus time_limit_ms. */
int32_t ultron_chess_solve_json(const uint8_t *request_json, size_t request_len,
                                uint8_t **out, size_t *out_len);

/* ---- Throttle: hard limits for model calls ----------------------------
 * By default spend state is in memory. Set optional "spend_state_path" in
 * limits JSON for a durable rolling spend journal; its parent must be a
 * canonical, symlink-free private directory (mode 0700). The spend file and
 * lock are owner-only (0600), and one Throttle instance holds the exclusive
 * lock for the lifetime of the instance. Existing spend is conservatively
 * held for a full window after restart; interrupted spend reservations are
 * charged and open the circuit breaker until owner review. Corrupt or
 * unavailable state fails closed. Limit refusals return ULTRON_LIMIT_EXCEEDED
 * with a code in out ("spend_exhausted", "circuit_open", ...); misuse
 * (unknown or stale lease, double release) returns ULTRON_DENIED with a code. */
typedef struct UltronThrottle UltronThrottle;

/* limits JSON: {"max_context_tokens","max_vram_mb","max_agent_slots",
 *               "max_spend_micros","spend_window_secs",
 *               "spend_state_path":"/canonical/private/ULTRON/spend-state.bin"}
 * The spend_state_path field is optional; all other fields are required. */
UltronThrottle *ultron_throttle_new(const uint8_t *limits_json, size_t limits_len,
                                    uint8_t **error_out, size_t *error_len);
void ultron_throttle_free(UltronThrottle *throttle);
/* agent: UTF-8 name. out: {"lease": n, "agent", "generation"}. Registering
 * the same agent again supersedes its earlier lease. */
int32_t ultron_throttle_register_agent(const UltronThrottle *throttle,
                                       const uint8_t *agent, size_t agent_len,
                                       uint8_t **out, size_t *out_len);
/* {"lease","request_key","amounts":{"context_tokens","vram_mb",
 *  "agent_slots","spend_micros"}} -> {"reservation": n}. All or nothing. */
int32_t ultron_throttle_reserve(const UltronThrottle *throttle,
                                const uint8_t *request_json, size_t request_len,
                                uint8_t **out, size_t *out_len);
/* {"lease","reservation","actual_spend_micros"} -> {"circuit_open": bool}.
 * Spending more than reserved, or past the window limit, opens the
 * circuit breaker: further reservations fail until the owner resets it. */
int32_t ultron_throttle_settle(const UltronThrottle *throttle,
                               const uint8_t *request_json, size_t request_len,
                               uint8_t **out, size_t *out_len);
/* {"lease","reservation"}: release without spending. */
int32_t ultron_throttle_release(const UltronThrottle *throttle,
                                const uint8_t *request_json, size_t request_len,
                                uint8_t **out, size_t *out_len);
/* Supervisor: the task holding `lease` ended; free what it held. */
int32_t ultron_throttle_reclaim(const UltronThrottle *throttle, uint64_t lease,
                                uint8_t **out, size_t *out_len);
/* out: {"context_tokens","vram_mb","agent_slots","reserved_spend_micros",
 *       "window_spend_micros","circuit_open","active_reservations"} */
int32_t ultron_throttle_usage(const UltronThrottle *throttle,
                              uint8_t **out, size_t *out_len);
/* Owner action (gate it behind owner authentication in the app). */
int32_t ultron_throttle_reset_circuit(const UltronThrottle *throttle);

/* ---- Cortex: Human Reconsideration Protocol ----------------------------
 * ULTRON may challenge an instruction at most 3 times. Verified facts must
 * quote a ledger entry verbatim; inferences must cite ledger entries;
 * uncertainty is stated as such. The owner decides. Carrying out a
 * "proceed" still needs the owner's token and goes through Sentinel: the
 * debate grants no authority. Protocol errors return ULTRON_INVALID_ARGUMENT
 * with a code ("quote_not_in_source", "debate_closed", ...). */
typedef struct UltronDeliberation UltronDeliberation;

/* proposal JSON: {"proposal_id","subject","tool","action"}. Returns null on
 * failure. out (free it either way): on success {"classification": {...},
 * "classification_source": "src-1"}, on failure the reason. */
UltronDeliberation *ultron_deliberation_new(const UltronKernel *kernel,
                                            const uint8_t *proposal_json, size_t proposal_len,
                                            uint8_t **out, size_t *out_len);
void ultron_deliberation_free(UltronDeliberation *deliberation);
/* Evidence the app observed: {"kind": "tool_output"|"observation"|"document",
 * "content"} -> {"source_id": "src-N"}. Owner statements and classifications
 * cannot be recorded here. Never let the model write ledger entries. */
int32_t ultron_deliberation_record(const UltronDeliberation *deliberation,
                                   const uint8_t *entry_json, size_t entry_len,
                                   uint8_t **out, size_t *out_len);
/* concern JSON (usually written by the model): {"summary", "evidence": [
 *   {"kind":"verified_fact","quote","source_id"} |
 *   {"kind":"inference","statement","based_on":[ids]} |
 *   {"kind":"uncertainty","statement"} ]} -> {"text", "challenge": {...}} */
int32_t ultron_deliberation_challenge(const UltronDeliberation *deliberation,
                                      const uint8_t *concern_json, size_t concern_len,
                                      uint8_t **out, size_t *out_len);
/* {"decision": "proceed"|"cancel", "reason"} -> {"closed": false,
 * "exchanges": n} or {"closed": true, "outcome": {"final_position",
 * "exchanges", "closed_by_limit", "transcript"}} */
int32_t ultron_deliberation_respond(const UltronDeliberation *deliberation,
                                    const uint8_t *response_json, size_t response_len,
                                    uint8_t **out, size_t *out_len);
/* ULTRON stops debating: {"outcome": {...}}. */
int32_t ultron_deliberation_accept(const UltronDeliberation *deliberation,
                                   uint8_t **out, size_t *out_len);
/* Carries out a closed deliberation with the owner's token (wire form).
 * Codes as for ultron_execute; a cancelled one is ULTRON_DENIED
 * "cancelled_by_owner". A denied attempt may be retried with another token;
 * one that ran may not ("already_carried_out"). */
int32_t ultron_deliberation_carry_out(const UltronKernel *kernel,
                                      const UltronDeliberation *deliberation,
                                      const uint8_t *token, size_t token_len,
                                      const uint8_t *input, size_t input_len,
                                      uint8_t **out, size_t *out_len);

void ultron_bytes_free(uint8_t *ptr, size_t len);

#ifdef __cplusplus
}
#endif

#endif /* ULTRON_H */
