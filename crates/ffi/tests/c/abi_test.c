/* Links against libultron_ffi.a exactly as the iPhone app does and drives
 * the C ABI end to end. Build and run: scripts/run_tests.sh */
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "ultron.h"

static int failures = 0;
#define CHECK(cond) do { if (!(cond)) { fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond); failures++; } } while (0)

static int32_t echo_tool(void *context, const uint8_t *inv, size_t inv_len,
                         const uint8_t *input, size_t input_len, UltronOutput *out) {
    int *calls = (int *)context;
    (*calls)++;
    /* The invocation names the tool and the permitted action. */
    if (inv_len == 0 || memmem(inv, inv_len, "\"tool\":\"echo.tool\"", 18) == NULL) return 1;
    ultron_output_write(out, (const uint8_t *)"ran:", 4);
    ultron_output_write(out, input, input_len);
    return 0;
}

static int32_t failing_tool(void *context, const uint8_t *inv, size_t inv_len,
                            const uint8_t *input, size_t input_len, UltronOutput *out) {
    (void)context; (void)inv; (void)inv_len; (void)input; (void)input_len;
    const char *msg = "device offline";
    ultron_output_write(out, (const uint8_t *)msg, strlen(msg));
    return 7;
}

static int out_equals(const uint8_t *out, size_t len, const char *expected) {
    return len == strlen(expected) && memcmp(out, expected, len) == 0;
}

int main(void) {
    const char *v = ultron_version();
    CHECK(v != NULL && strncmp(v, "ULTRON AI 4.1", 13) == 0);

    uint8_t seed[32], pk[32];
    CHECK(ultron_generate_seed(seed) == ULTRON_OK);
    CHECK(ultron_public_key(seed, pk) == ULTRON_OK);
    char pkhex[65];
    for (int i = 0; i < 32; i++) snprintf(pkhex + 2 * i, 3, "%02x", pk[i]);

    uint8_t *err = NULL; size_t err_len = 0;
    const char *bad = "{\"workspace_roots\":[\"/w\"],\"trusted_owner_keys\":[],\"x\":1}";
    CHECK(ultron_kernel_new((const uint8_t *)bad, strlen(bad), &err, &err_len) == NULL);
    CHECK(err != NULL && err_len > 0);
    ultron_bytes_free(err, err_len);

    char cfg[512];
    snprintf(cfg, sizeof cfg, "{\"workspace_roots\":[\"/w\"],\"trusted_owner_keys\":[\"%s\"]}", pkhex);
    UltronKernel *k = ultron_kernel_new((const uint8_t *)cfg, strlen(cfg), &err, &err_len);
    CHECK(k != NULL);
    if (!k) return 1;

    int calls = 0;
    CHECK(ultron_register_tool(k, "echo.tool", echo_tool, &calls) == ULTRON_OK);
    CHECK(ultron_register_tool(k, "echo.tool", echo_tool, &calls) == ULTRON_ALREADY_EXISTS);
    CHECK(ultron_register_tool(k, "Bad Name", echo_tool, &calls) == ULTRON_INVALID_ARGUMENT);
    CHECK(ultron_register_tool(k, "fail.tool", failing_tool, NULL) == ULTRON_OK);
    CHECK(ultron_register_tool(k, "null.tool", NULL, NULL) == ULTRON_INVALID_ARGUMENT);

    long now = (long)time(NULL);
    char issue[512];
    snprintf(issue, sizeof issue,
             "{\"subject\":\"jarvis\",\"tool\":\"echo.tool\",\"action\":{\"kind\":\"file_read\",\"path\":\"/w/note.txt\"},"
             "\"ceiling\":\"T0\",\"not_before\":%ld,\"expires_at\":%ld}", now - 5, now + 300);
    uint8_t *tok = NULL; size_t tok_len = 0;
    CHECK(ultron_issue_token(seed, (const uint8_t *)issue, strlen(issue), &tok, &tok_len) == ULTRON_OK);
    char req[2048];
    snprintf(req, sizeof req,
             "{\"subject\":\"jarvis\",\"tool\":\"echo.tool\",\"action\":{\"kind\":\"file_read\",\"path\":\"/w/note.txt\"},"
             "\"token\":\"%.*s\"}", (int)tok_len, (const char *)tok);

    uint8_t *out = NULL; size_t out_len = 0;
    CHECK(ultron_execute(k, (const uint8_t *)req, strlen(req), (const uint8_t *)"hello", 5, &out, &out_len) == ULTRON_OK);
    CHECK(out_equals(out, out_len, "ran:hello"));
    ultron_bytes_free(out, out_len);
    CHECK(calls == 1);

    /* Replay: denied, tool not called again. */
    CHECK(ultron_execute(k, (const uint8_t *)req, strlen(req), NULL, 0, &out, &out_len) == ULTRON_DENIED);
    CHECK(out_equals(out, out_len, "token_already_used"));
    ultron_bytes_free(out, out_len);
    CHECK(calls == 1);

    /* Malformed request and null pointers. */
    const char *junk = "{\"subject\":\"jarvis\"}";
    CHECK(ultron_execute(k, (const uint8_t *)junk, strlen(junk), NULL, 0, &out, &out_len) == ULTRON_DENIED);
    CHECK(out_equals(out, out_len, "malformed_request"));
    ultron_bytes_free(out, out_len);
    CHECK(ultron_execute(k, (const uint8_t *)req, strlen(req), NULL, 0, NULL, &out_len) == ULTRON_INVALID_ARGUMENT);
    CHECK(ultron_execute(NULL, (const uint8_t *)req, strlen(req), NULL, 0, &out, &out_len) == ULTRON_INVALID_ARGUMENT);
    CHECK(out == NULL && out_len == 0);
    CHECK(calls == 1);

    /* A failing tool reports its message. */
    snprintf(issue, sizeof issue,
             "{\"subject\":\"jarvis\",\"tool\":\"fail.tool\",\"action\":{\"kind\":\"file_read\",\"path\":\"/w/x\"},"
             "\"ceiling\":\"T0\",\"not_before\":%ld,\"expires_at\":%ld}", now - 5, now + 300);
    ultron_bytes_free(tok, tok_len);
    CHECK(ultron_issue_token(seed, (const uint8_t *)issue, strlen(issue), &tok, &tok_len) == ULTRON_OK);
    snprintf(req, sizeof req,
             "{\"subject\":\"jarvis\",\"tool\":\"fail.tool\",\"action\":{\"kind\":\"file_read\",\"path\":\"/w/x\"},"
             "\"token\":\"%.*s\"}", (int)tok_len, (const char *)tok);
    CHECK(ultron_execute(k, (const uint8_t *)req, strlen(req), NULL, 0, &out, &out_len) == ULTRON_TOOL_FAILED);
    CHECK(out_equals(out, out_len, "device offline"));
    ultron_bytes_free(out, out_len);
    ultron_bytes_free(tok, tok_len);

    /* Classification preview. */
    const char *act = "{\"kind\":\"file_read\",\"path\":\"/w/a.txt\"}";
    CHECK(ultron_classify(k, (const uint8_t *)act, strlen(act), &out, &out_len) == ULTRON_OK);
    CHECK(memmem(out, out_len, "\"tier\":\"T0\"", 11) != NULL);
    ultron_bytes_free(out, out_len);

    /* Canonical identity, compared with testvectors/canonical_resources.json. */
    const char *res = "{\"kind\":\"file\",\"path\":\"/tmp/a.txt\"}";
    static const uint8_t expect[] = {0x01, 0, 0, 0, 0, 0, 0, 0, 0x0a, '/', 't', 'm', 'p', '/', 'a', '.', 't', 'x', 't'};
    CHECK(ultron_canonical_resource((const uint8_t *)res, strlen(res), &out, &out_len) == ULTRON_OK);
    CHECK(out_len == sizeof expect && memcmp(out, expect, sizeof expect) == 0);
    ultron_bytes_free(out, out_len);

    /* Chess: mate in two. */
    const char *fen = "k7/8/2K5/8/8/8/8/7R w - - 0 1";
    CHECK(ultron_chess_solve((const uint8_t *)fen, strlen(fen), 3, 1000000, &out, &out_len) == ULTRON_OK);
    CHECK(memmem(out, out_len, "\"outcome\":\"mate\"", 16) != NULL);
    CHECK(memmem(out, out_len, "\"moves\":2", 9) != NULL);
    ultron_bytes_free(out, out_len);

    ultron_kernel_free(k);
    ultron_kernel_free(NULL);
    ultron_bytes_free(NULL, 0);

    if (failures) { fprintf(stderr, "%d C ABI check(s) failed\n", failures); return 1; }
    printf("C ABI: all checks passed\n");
    return 0;
}
