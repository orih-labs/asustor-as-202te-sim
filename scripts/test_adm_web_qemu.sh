#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Automated check of the ADM web simulator (scripts/run_adm_web.sh):
# the REAL ADM lighttpd + first-boot webman CGIs served over the L2 sandbox.
#
# Verifies:
#   - GET /index.cgi          -> 200, redirect meta to /initial/
#   - GET /initial/index.cgi  -> 200, ExtJS setup-wizard HTML
#   - GET /initial/init.page  -> 200
#   - GET wizard assets       -> 200 (theme css, ext-all.js, locale js)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${ADM_WEB_TEST_PORT:-8211}"
WORK="${ADM_WEB_TEST_WORK:-/tmp/opencode/as202te-admweb-test}"
LOG="$WORK/lighttpd.log"
[ -x "$ROOT/sim/sysroot/usr/sbin/lighttpd" ] || {
    echo "missing sim/sysroot; run scripts/prepare_sysroot.sh X86_3.5.9.RWM1.img" >&2
    exit 1
}
command -v curl >/dev/null || { echo "curl not found" >&2; exit 1; }
mkdir -p "$WORK"; rm -f "$LOG" "$WORK"/*.html

ADM_WEB_PORT="$PORT" timeout 60 "$ROOT/scripts/run_adm_web.sh" \
    > "$LOG" 2>&1 &
SRV=$!
cleanup() { kill "$SRV" 2>/dev/null || true; wait "$SRV" 2>/dev/null || true; }
trap cleanup EXIT

ok=0
for _ in $(seq 1 20); do
    if curl -sS -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/index.cgi" \
        | grep -q 200; then ok=1; break; fi
    sleep 0.5
done
[ "$ok" = 1 ] || { echo "RESULT: FAIL (web server did not come up)" >&2
                   tail -40 "$LOG" >&2; exit 1; }

check() { # url, expect_status, expect_pattern (optional), outfile
    local url="$1" status="$2" pattern="${3:-}" out="$4"
    curl -sS -o "$out" -w '%{http_code}' "http://127.0.0.1:${PORT}${url}" > "$out.code"
    if [ "$(cat "$out.code")" != "$status" ]; then
        echo "RESULT: FAIL (GET $url -> $(cat "$out.code"), want $status)" >&2
        tail -40 "$LOG" >&2; exit 1
    fi
    if [ -n "$pattern" ] && ! grep -q "$pattern" "$out"; then
        echo "RESULT: FAIL (GET $url missing '$pattern')" >&2
        head -c 400 "$out" >&2; echo >&2; exit 1
    fi
    echo "GET $url -> $status OK"
}

check "/index.cgi" 200 "url=/initial/" "$WORK/index.html"
check "/initial/index.cgi" 200 "ext-5.0.1" "$WORK/initial.html"
check "/initial/init.page" 200 "" "$WORK/init.page.html"
check "/initial/init.js" 200 "" "$WORK/init.js"
check "/initial/resources/default/css/style.css" 200 "" "$WORK/style.css"
check "/initial/resources/default/images/favicon.ico" 200 "" "$WORK/favicon.ico"
check "/jslibs/ext-5.0.1/ext-all.js" 200 "" "$WORK/ext-all.js"

echo "RESULT: PASS (real ADM lighttpd + first-boot webman CGIs in the L2 sandbox)"
echo "  http://127.0.0.1:${PORT}/  -> first-boot redirect to the setup wizard"
