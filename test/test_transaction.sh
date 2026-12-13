#!/bin/sh
# Exercise the actual CLI against a disposable filesystem and deterministic services.
set -eu
S=${1:-$(dirname "$0")/../dns-setup.sh}
W=$(mktemp -d /tmp/dnstest.XXXXXX)
export W
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/etc/unbound" "$W/bin" "$W/etc/NetworkManager" "$W/etc/systemd/network" "$W/var/lib/dns-setup"
D=$W/var/lib/dns-setup
sed -e "s|/etc/|$W/etc/|g;s|/usr/share/|$W/usr/share/|g;s|/usr/lib/|$W/usr/lib/|g;s|/var/|$W/var/|g" -e 's/^require_root$/:/' "$S" > "$W/cmd"
grep -q "^STATE=$D" "$W/cmd" || exit 1
cat > "$W/bin/stub" <<'END'
#!/bin/sh
case ${0##*/} in
  systemctl)
    op=$1; shift; if [ "${1:-}" = --quiet ]; then shift; fi
    f=$W/$1
    case $op in
      is-active) if [ -e "$f.run" ]; then echo active; else echo inactive; exit 3; fi ;;
      is-enabled) if [ -e "$f.boot" ]; then echo enabled; else echo disabled; exit 1; fi ;;
      enable) touch "$f.boot";;
      disable) if [ "$1" = --now ]; then rm -f "$W/$2.run" "$W/$2.boot"; else rm -f "$f.boot"; fi;;
      start|restart) if [ -f "$W/startfail" ] && grep -q forward-addr "$W/etc/unbound/unbound.conf"; then exit 1; fi; touch "$f.run";;
      stop) rm -f "$f.run";;
      list-unit-files) echo systemd-networkd.service;;
    esac;;
  wget) exit 1;;
  curl) exit 1;;
  dig) case "$*" in
    *+stats*) printf 'status: NOERROR, ANSWER: 1\n;; Query time: 12 msec\n';;
    *@127.0.0.1*) [ -e "$W/unbound.run" ] && echo 192.0.2.5;;
    *) exit 1;; esac;;
  getent) [ ! -f "$W/bad" ] || exit 1; echo '192.0.2.5 test';;
  lsattr) [ ! -f "$W/immutable" ] || echo '----i---- file';;
  chattr) if [ "$1" = +i ]; then touch "$W/immutable"; else rm -f "$W/immutable"; fi;;
  apk|apt-get) touch "$W/installed"; exit 1;;
  unbound-checkconf) if [ -f "$W/signal" ]; then kill -TERM "$PPID"; fi;;
  id) exit 1;;
esac
exit 0
END
chmod +x "$W/bin/stub"
for tool in systemctl rc-update rc-service networkctl nmcli dhcpcd resolvconf getent dig wget curl chattr lsattr id apt-get apk unbound unbound-checkconf; do ln -s stub "$W/bin/$tool"; done
export PATH="$W/bin:$PATH"
touch "$W/etc/debian_version" "$W/systemd-resolved.run" "$W/systemd-resolved.boot" "$W/etc/systemd/network/eth.network"
echo 'nameserver 192.0.2.1' > "$W/etc/provider"
ln -s provider "$W/etc/resolv.conf"
echo before > "$W/etc/unbound/unbound.conf"
echo 192.0.2.8 > "$D/nodes.cache"
pass=0
check() { if "$@"; then pass=$((pass+1)); else echo "[FAIL] $*"; cat "$W/log"; exit 1; fi; }
cli() { sh "$W/cmd" "$@" > "$W/log" 2>&1; }
fail() { if cli "$@"; then echo "[FAIL] unexpected success $*"; exit 1; fi; }
sed 's/^    missing=$(missing_deps)$/    missing=dig/' "$W/cmd" > "$W/nodeps"
if sh "$W/nodeps" --dry-run > "$W/log" 2>&1; then exit 1; fi
check test ! -e "$W/installed"
check grep -q '预演不装包' "$W/log"
check cli --dry-run
check test -L "$W/etc/resolv.conf"
check test ! -d "$D/backup"
check grep -q '192.0.2.8@53' "$W/log"
mkdir "$D/lock"; fail --auto; check test -d "$D/lock"; rmdir "$D/lock"
touch "$W/startfail"; fail --auto; rm "$W/startfail"
check grep -qx before "$W/etc/unbound/unbound.conf"
check test ! -f "$W/unbound.boot"
touch "$W/bad"; fail --auto; rm "$W/bad"
check test -L "$W/etc/resolv.conf"
check test -e "$W/systemd-resolved.run"
check test ! -e "$W/etc/dhcpcd.enter-hook"
check test ! -e "$D/lock"
check cli --auto
check test -f "$W/immutable"
check test -f "$W/unbound.run"
check grep -qx 'nameserver 127.0.0.1' "$W/etc/resolv.conf"
check test ! -f "$W/systemd-resolved.run"
cp "$W/etc/dhcpcd.enter-hook" "$W/expected"
touch "$W/bad"; fail --auto; rm "$W/bad"
check cmp "$W/expected" "$W/etc/dhcpcd.enter-hook"
check test -f "$W/immutable"
check test -f "$W/unbound.run"
touch "$W/signal"; fail --auto; rm "$W/signal"
check test ! -d "$D/lock"
check grep -q forward-addr "$W/etc/unbound/unbound.conf"
check cli --doctor --json
check grep -q '"healthy":true' "$W/log"
check cli --list-backups
stamp=$(awk '$2=="original"{print $1;exit}' "$W/log")
check test -n "$stamp"
check cli --restore "$stamp"
check test -L "$W/etc/resolv.conf"
check test ! -f "$W/unbound.run"
check cli --auto
check cli --uninstall
check test -L "$W/etc/resolv.conf"
check test -f "$W/systemd-resolved.boot"
check grep -qx before "$W/etc/unbound/unbound.conf"
check test ! -e "$W/etc/NetworkManager/conf.d/99-dns-setup.conf"
printf 'PASS=%s FAIL=0\n' "$pass"
