#!/bin/sh
# No daemon or system user required: only override the local sandbox paths.
set -eu
if ! command -v unbound-checkconf >/dev/null 2>&1; then echo 'SKIP: unbound-checkconf not installed'; exit 0; fi
S=${1:-$(dirname "$0")/../dns-setup.sh}
W=$(mktemp -d /tmp/dns-conf.XXXXXX)
trap 'rm -rf "$W"' EXIT
sed '/^detect_system$/,$d' "$S" > "$W/lib"
. "$W/lib"
RUN_DIR=$W; DRY_RUN=1; PRIMARY_SERVER=''; BACKUP_SERVERS=''
mkdir "$W/bin"
real_check=$(command -v unbound-checkconf)
export W real_check
cat > "$W/bin/unbound-checkconf" <<'END'
#!/bin/sh
set -eu
sed '/^server:$/a\
    username: ""\
    directory: "/tmp"\
    chroot: ""' "$1" > "$W/isolated.conf"
exec "$real_check" "$W/isolated.conf"
END
chmod +x "$W/bin/unbound-checkconf"
export PATH="$W/bin:$PATH"
n=0
for mem in 128 256 512 1024 2048; do
    resource_profile "$mem"
    for transport in udp tcp; do
        write_unbound_conf '192.0.2.1 2001:db8::1' "$transport" > "$W/out" || { cat "$W/out"; exit 1; }
        n=$((n+1))
    done
done
printf 'PASS=%s FAIL=0\n' "$n"
