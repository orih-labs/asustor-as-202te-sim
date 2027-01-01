#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# run_adm_web.sh - run the REAL ADM web stack (lighttpd 1.4.29 + webman CGIs)
# inside the L2 sandbox and expose it on a host port.
#
#   scripts/run_adm_web.sh            # http://127.0.0.1:8000/  (foreground)
#   ADM_WEB_PORT=8200 scripts/run_adm_web.sh
#   ADM_WEB_PORTAL=1 scripts/run_adm_web.sh   # also bind /usr/builtin (portal)
#
# What runs:
#   - the real /usr/sbin/lighttpd from ADM 3.5.9.RWM1 (qemu-i386 + proot),
#   - the real webman CGIs: /usr/webman/index.cgi (first-boot redirect) and
#     /usr/webman/initial/* (setup wizard: initial.cgi, firmwareupdate.cgi,
#     sysreset.cgi, firmwarestatus.cgi).
#   - the CGIs execute against the seeded /dev/shm mocks (.nas.summary,
#     .nas.diskstat, .nas.partstat, HALINFO, sem.*).
#
# With ADM_WEB_PORTAL=1 the extracted builtin tree
# (extracted/builtin_root/usr/builtin, containing webman/portal/index.cgi +
# libappcentral.so) is bind-mounted at /usr/builtin as well; portal CGIs need
# LD_LIBRARY_PATH=/usr/builtin/lib.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SYSROOT="$ROOT/sim/sysroot"
PORT="${ADM_WEB_PORT:-8000}"

[ -x "$SYSROOT/usr/sbin/lighttpd" ] || {
    echo "missing $SYSROOT/usr/sbin/lighttpd; run:" >&2
    echo "  scripts/install_tooling.sh && scripts/prepare_sysroot.sh X86_3.5.9.RWM1.img" >&2
    exit 1
}

# portal mode: bind the builtin tree and expose its lib dir to the CGIs
BINDS="/dev/null:/dev/null /dev/zero:/dev/zero /dev/urandom:/dev/urandom"
LDLIB=""
if [ "${ADM_WEB_PORTAL:-0}" = "1" ]; then
    BUILTIN="$ROOT/extracted/builtin_root/usr/builtin"
    [ -d "$BUILTIN" ] || {
        echo "ADM_WEB_PORTAL=1 needs extracted/builtin_root (from the official .img)" >&2
        exit 1
    }
    BINDS="$BINDS $BUILTIN:/usr/builtin"
    # expose the portal CGIs under /portal/ (docroot is /usr/webman)
    ln -sfn /usr/builtin/webman/portal "$SYSROOT/usr/webman/portal"
    # portal CGIs link libappcentral.so from /usr/builtin/lib
    LDLIB="/usr/builtin/lib"
fi

# runtime overlay (recreated each run)
mkdir -p "$SYSROOT"/{var/log/lighttpd,var/run,var/cache/lighttpd,tmp,var/tmp}
mkdir -p "$SYSROOT/volume1/.@uploads"

# NOTE: sysroot/usr/etc is a symlink to usr/etc.base; never rm/cp through it
# (that would delete the vendor tree).  The generated conf is self-contained.
CONFF="$SYSROOT/usr/etc/adm-sim.conf"
cat > "$CONFF" <<'EOF'
server.modules = ( "mod_access", "mod_cgi", "mod_accesslog", "mod_setenv" )
server.port = __PORT__
server.bind = "0.0.0.0"
server.document-root = "/usr/webman/"
index-file.names = ( "index.cgi", "index.html" )
cgi.assign = ( ".cgi" => "" )
server.errorlog = "/var/log/lighttpd/error.log"
accesslog.filename = "/var/log/lighttpd/access.log"
server.upload-dirs = ( "/volume1/.@uploads" )
server.pid-file = "/var/run/lighttpd.pid"
dir-listing.activate = "disable"
setenv.add-environment = (
    "PATH" => "/usr/local/bin:/usr/bin:/bin:/sbin:/usr/sbin",
    "SESSIONDIR" => "/tmp"
    __LDLIB__
)
mimetype.assign = (
    ".css" => "text/css", ".js" => "application/javascript",
    ".png" => "image/png", ".gif" => "image/gif", ".jpg" => "image/jpeg",
    ".jpeg" => "image/jpeg", ".html" => "text/html", ".page" => "text/html",
    ".json" => "application/json", ".svg" => "image/svg+xml",
    ".woff" => "font/woff", ".woff2" => "font/woff2", ".ttf" => "font/ttf",
    ".ico" => "image/x-icon", ".gz" => "application/gzip",
    ".txt" => "text/plain"
)
EOF
if [ -n "$LDLIB" ]; then
    sed -i "s|    __LDLIB__|    , \"LD_LIBRARY_PATH\" => \"$LDLIB\"|" "$CONFF"
else
    sed -i '/__LDLIB__/d' "$CONFF"
fi
sed -i "s|__PORT__|$PORT|" "$CONFF"

export SIM_CAPTURE_SHM="${ADM_WEB_SHM_OUT:-$ROOT/local-runs/admweb-shm}"
mkdir -p "$SIM_CAPTURE_SHM"
export SIM_EXTRA_BINDS="$BINDS"

echo "ADM web simulator: http://127.0.0.1:${PORT}/  (Ctrl+C to stop)"
exec sim/tools/sandbox.sh "$SYSROOT" /usr/sbin/lighttpd -D -f /usr/etc/adm-sim.conf
