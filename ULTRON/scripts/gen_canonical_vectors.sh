#!/bin/sh
# Independent reference implementation of the ULTRON canonical resource
# encoding, written in POSIX sh + xxd + openssl so that neither the Rust nor
# the Python implementation generates its own expected values.
#
#   FILE:    0x01 || u64_be(len) || UTF8(path)
#   NETWORK: 0x02 || u64_be(len) || UTF8(host) || u16_be(port)
#   PROCESS: 0x03 || u64_be(len) || UTF8(executable)
#   hash = SHA-256(canonical bytes)
#
# Non-ASCII characters are written as explicit UTF-8 octal escapes.
# Usage: sh scripts/gen_canonical_vectors.sh > testvectors/canonical_resources.json
set -eu

rep() { # rep CHAR COUNT
  i=0; out=""
  while [ "$i" -lt "$2" ]; do out="$out$1"; i=$((i + 1)); done
  printf '%s' "$out"
}

bytes() { # bytes TAG VALUE_PRINTF_FORMAT [PORT]
  tag=$1; fmt=$2; port=${3:-}
  len=$(printf "$fmt" | wc -c | tr -d ' ')
  { printf "\\$(printf '%03o' "$tag")"
    printf '%016x' "$len" | xxd -r -p
    printf "$fmt"
    if [ -n "$port" ]; then printf '%04x' "$port" | xxd -r -p; fi; }
}

first=1
vector() { # vector NAME TAG VALUE_FMT JSON_RESOURCE [PORT]
  b_hex=$(bytes "$2" "$3" "${5:-}" | xxd -p | tr -d '\n')
  b_sha=$(bytes "$2" "$3" "${5:-}" | openssl dgst -sha256 -r | cut -d' ' -f1)
  [ "$first" = 1 ] || printf ',\n'
  first=0
  printf '    {"name": "%s", "resource": %s, "canonical_hex": "%s", "sha256_hex": "%s"}' "$1" "$4" "$b_hex" "$b_sha"
}

A4095=$(rep a 4095)
L63A=$(rep a 63); L63B=$(rep b 63); L63C=$(rep c 63); L61D=$(rep d 61)

printf '{\n  "spec": "ULTRON 4.1 canonical resource encoding v1",\n  "generator": "scripts/gen_canonical_vectors.sh (POSIX sh + xxd + openssl)",\n  "valid": [\n'
vector file_simple 1 '/tmp/a.txt' '{"kind": "file", "path": "/tmp/a.txt"}'
vector file_root 1 '/' '{"kind": "file", "path": "/"}'
vector file_spaces 1 '/w/my file (1).txt' '{"kind": "file", "path": "/w/my file (1).txt"}'
vector file_nfc_cafe 1 '/Users/owner/caf\303\251.txt' '{"kind": "file", "path": "/Users/owner/caf\u00e9.txt"}'
vector file_nfd_cafe 1 '/Users/owner/cafe\314\201.txt' '{"kind": "file", "path": "/Users/owner/cafe\u0301.txt"}'
vector file_emoji 1 '/w/\360\237\232\200.txt' '{"kind": "file", "path": "/w/\ud83d\ude80.txt"}'
vector file_cjk 1 '/w/\346\227\245\346\234\254.txt' '{"kind": "file", "path": "/w/\u65e5\u672c.txt"}'
vector file_max_length_4096 1 "/$A4095" "{\"kind\": \"file\", \"path\": \"/$A4095\"}"
vector network_https 2 'api.anthropic.com' '{"kind": "network", "host": "api.anthropic.com", "port": 443}' 443
vector network_ipv4_lan 2 '192.168.1.20' '{"kind": "network", "host": "192.168.1.20", "port": 11434}' 11434
vector network_port_min 2 'a.io' '{"kind": "network", "host": "a.io", "port": 1}' 1
vector network_port_max 2 'a.io' '{"kind": "network", "host": "a.io", "port": 65535}' 65535
vector network_label_63 2 "$L63A.com" "{\"kind\": \"network\", \"host\": \"$L63A.com\", \"port\": 443}" 443
vector network_host_253 2 "$L63A.$L63B.$L63C.$L61D" "{\"kind\": \"network\", \"host\": \"$L63A.$L63B.$L63C.$L61D\", \"port\": 443}" 443
vector process_grep 3 '/usr/bin/grep' '{"kind": "process", "executable": "/usr/bin/grep"}'
vector process_unicode 3 '/Applications/\303\211diteur' '{"kind": "process", "executable": "/Applications/\u00c9diteur"}'
printf '\n  ],\n'

cat <<JSON
  "invalid": [
    {"name": "file_empty", "resource": {"kind": "file", "path": ""}, "error": "empty_value"},
    {"name": "file_relative", "resource": {"kind": "file", "path": "tmp/a"}, "error": "not_absolute"},
    {"name": "file_too_long_4097", "resource": {"kind": "file", "path": "/a$A4095"}, "error": "too_long"},
    {"name": "file_nul", "resource": {"kind": "file", "path": "/a\u0000b"}, "error": "control_character"},
    {"name": "file_newline", "resource": {"kind": "file", "path": "/a\nb"}, "error": "control_character"},
    {"name": "file_del", "resource": {"kind": "file", "path": "/a\u007fb"}, "error": "control_character"},
    {"name": "file_c1_nel", "resource": {"kind": "file", "path": "/a\u0085b"}, "error": "control_character"},
    {"name": "file_control_before_absolute_check", "resource": {"kind": "file", "path": "a\tb"}, "error": "control_character"},
    {"name": "network_empty", "resource": {"kind": "network", "host": "", "port": 443}, "error": "empty_value"},
    {"name": "network_uppercase", "resource": {"kind": "network", "host": "API.anthropic.com", "port": 443}, "error": "invalid_host_character"},
    {"name": "network_unicode_host", "resource": {"kind": "network", "host": "b\u00fccher.de", "port": 443}, "error": "invalid_host_character"},
    {"name": "network_ipv6_literal", "resource": {"kind": "network", "host": "::1", "port": 443}, "error": "invalid_host_character"},
    {"name": "network_host_254", "resource": {"kind": "network", "host": "a$L63A.$L63B.$L63C.$L61D", "port": 443}, "error": "too_long"},
    {"name": "network_label_64", "resource": {"kind": "network", "host": "a$L63A.com", "port": 443}, "error": "invalid_host_label"},
    {"name": "network_empty_label", "resource": {"kind": "network", "host": "a..com", "port": 443}, "error": "invalid_host_label"},
    {"name": "network_trailing_dot", "resource": {"kind": "network", "host": "a.com.", "port": 443}, "error": "invalid_host_label"},
    {"name": "network_leading_hyphen", "resource": {"kind": "network", "host": "-a.com", "port": 443}, "error": "invalid_host_label"},
    {"name": "network_short_ipv4", "resource": {"kind": "network", "host": "127.1", "port": 443}, "error": "invalid_ipv4_literal"},
    {"name": "network_octal_ipv4", "resource": {"kind": "network", "host": "010.0.0.1", "port": 443}, "error": "invalid_ipv4_literal"},
    {"name": "network_ipv4_out_of_range", "resource": {"kind": "network", "host": "256.1.1.1", "port": 443}, "error": "invalid_ipv4_literal"},
    {"name": "network_port_zero", "resource": {"kind": "network", "host": "a.io", "port": 0}, "error": "invalid_port"},
    {"name": "process_relative", "resource": {"kind": "process", "executable": "grep"}, "error": "not_absolute"}
  ],
  "schema_invalid": [
    {"name": "unknown_kind", "json": "{\"kind\": \"unknown\", \"path\": \"/x\"}"},
    {"name": "extra_field", "json": "{\"kind\": \"file\", \"path\": \"/x\", \"extra\": 1}"},
    {"name": "missing_field", "json": "{\"kind\": \"file\"}"},
    {"name": "port_too_large", "json": "{\"kind\": \"network\", \"host\": \"a.io\", \"port\": 65536}"},
    {"name": "port_negative", "json": "{\"kind\": \"network\", \"host\": \"a.io\", \"port\": -1}"},
    {"name": "port_as_string", "json": "{\"kind\": \"network\", \"host\": \"a.io\", \"port\": \"443\"}"},
    {"name": "port_as_float", "json": "{\"kind\": \"network\", \"host\": \"a.io\", \"port\": 443.0}"},
    {"name": "path_not_string", "json": "{\"kind\": \"file\", \"path\": 5}"},
    {"name": "lone_surrogate", "json": "{\"kind\": \"file\", \"path\": \"/\\\\ud800\"}"}
  ]
}
JSON
