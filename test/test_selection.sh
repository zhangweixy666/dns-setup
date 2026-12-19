#!/bin/sh
set -eu
S=${1:-$(dirname "$0")/../dns-setup.sh}
W=$(mktemp -d /tmp/dns-select.XXXXXX)
trap 'rm -rf "$W"' EXIT
sed '/^detect_system$/,$d' "$S" > "$W/lib"
. "$W/lib"
RUN_DIR=$W
pass=0
check() { if "$@"; then pass=$((pass+1)); else echo "FAIL: $*"; exit 1; fi; }
COUNT=2
printf '192.0.2.4 1 240 2 20\n192.0.2.5 1 5 1 4\n' > "$W/input"
check rank_dns "$W/input"
check test "$CHOSEN_PROTO:$CHOSEN_SERVER" = tcp:192.0.2.4
check test -z "$BACKUP_SERVERS"
printf '192.0.2.4 2 20 2 20\n192.0.2.5 2 30 1 4\n' > "$W/input"
check rank_dns "$W/input"
check test "$CHOSEN_PROTO:$BACKUP_SERVERS" = udp:192.0.2.5
PROTOCOL=tcp
check rank_dns "$W/input"
check test "$CHOSEN_PROTO" = tcp
if rank_dns /dev/null; then exit 1; fi
dig() {
    case "$*" in *+notcp*+ignore*) flags='qr tc rd';; *+tcp*) flags='qr rd';; *) exit 1;; esac
    printf ';; status: NOERROR, id: 12\n;; flags: %s; QUERY: 1, ANSWER: 1\n;; Query time: 12 msec\n' "$flags"
}
check test "$(measure_dns 192.0.2.1 +notcp)" = '0 0'
check test "$(measure_dns 192.0.2.1 +tcp)" = '2 12'
for spec in 128:2:4:4 256:2:4:4 512:4:8:6 1024:8:16:6 2048:16:32:8; do
    unset SCAN_PARALLEL
    resource_profile "${spec%%:*}"
    check test "$MSG_MB:$RR_MB:$SCAN_PARALLEL" = "${spec#*:}"
done
SCAN_PARALLEL=1; resource_profile 256
check test "$SCAN_PARALLEL" = 1
NODE_CACHE=$W/cache
DRY_RUN=1
download_text() { return 1; }
echo 'not-an-ip 999.1.1.1' > "$NODE_CACHE"
if load_akdns_nodes; then exit 1; fi
echo '192.0.2.7 192.0.2.7 junk' > "$NODE_CACHE"
touch -t 202001010000 "$NODE_CACHE"
check load_akdns_nodes > "$W/out"
check grep -q '超过 7 天' "$W/out"
check test "$DNS_LIST" = 192.0.2.7
printf 'PASS=%s FAIL=0\n' "$pass"
