#!/usr/bin/env bash
# Distro tests for skvpn: run install.sh for real, as root, inside a container of an
# actual distribution — the one thing tests/run.sh cannot do. There the installer writes
# a scratch SYSCONFDIR with systemd stubbed; here it writes a real /etc, with the real
# package manager having put the real dependencies there, by running the very commands
# the preflight printed when it refused. Each outer container also starts its own dockerd
# and proves an inner Ubuntu container can use its repositories while the TUN is active.
#
#   tests/distro.sh              every distribution below
#   tests/distro.sh debian       just one
#
# Needs docker or podman. In CI this runs on push to master, weekly, and by hand — never
# on pull requests: a flaky mirror must not redden someone's change. Images are :latest
# on purpose — the weekly run is the upstream-drift detector, so no assertion may depend
# on what an image happens to carry already
set -euo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO=$(dirname "$HERE")

declare -A IMAGE=(
  [debian]=docker.io/library/debian:latest
  [ubuntu]=docker.io/library/ubuntu:latest
  [arch]=docker.io/library/archlinux:latest
  [fedora]=docker.io/library/fedora:latest
)

# Containers have no PID-1 systemd; --no-systemd is a real install that skips the live
# systemctl calls, which is exactly what it exists for. The split entries are the
# declared layer of the split test below: curl goes direct by process name, and the
# path wildcard and the CIDR are there for the installed sing-box to accept — a field
# the distribution's build does not know would refuse the whole base. The bypass flags
# give the script every rule it has, and the guard zone is the site the guard test refuses —
# without a leading dot, which in sing-box would match the subdomains only
SPLIT_ZONE=skvpn.test
SPLIT_HOST=split.$SPLIT_ZONE
SPLIT_ADDRESS=198.51.100.11
PING_HOST=probe.skvpn.invalid
PING_ADDRESS=198.51.100.10
MARK_ADDRESS=198.51.100.12
INSTALL_FLAGS=(--no-systemd --docker --tailscale --syncthing --guard-zone example.org --split curl --split path '/opt/*/bin/tor' --split ip 10.99.0.0/16 --split domain "https://$SPLIT_ZONE/")
UNINSTALL_FLAGS=(--no-systemd)

# Tor on every distribution: Arch's transport is an AUR package, which the harness builds
# the way `paru -S` would
declare -A TOR_FLAGS=(
  [debian]=--tor
  [ubuntu]=--tor
  [arch]=--tor
  [fedora]=--tor
)

# Bootstrap: only what the harness itself needs in a minimal image — never a dependency
# the preflight's guidance is supposed to provide, or the guidance test would pass
# because the answer was planted. Two kinds live here: the package manager's own
# prerequisite (Arch's sync database — the printed pacman -S cannot work against an
# empty one, and no reader of a refusal is ever told to type the refresh), and the
# platform baseline — skvpn is a tool for systemd Linux, every real host has
# systemd-sysusers for the sing-box package's postinst, and these images do not
declare -A BOOTSTRAP=(
  [debian]='apt-get update -qq && apt-get install -y -qq systemd'
  [ubuntu]='apt-get update -qq && apt-get install -y -qq systemd'
  [arch]='pacman -Syu --noconfirm'
  [fedora]='dnf install -y -q systemd'
)

# Test-harness dependency only. install.sh never installs Docker and does not require it;
# these commands equip each disposable outer container to run the DinD smoke test below.
declare -A DIND_INSTALL=(
  [debian]='apt-get install -y -qq docker.io'
  [ubuntu]='apt-get install -y -qq docker.io'
  [arch]='pacman -S --noconfirm docker'
  [fedora]='dnf install -y -q moby-engine'
)

# Test-harness dependencies only, both for the probe server the ping test starts: the
# tools that make its certificate, and the way each distribution takes a new trust anchor
# into the store the probe's TLS stack reads
declare -A PING_DEPS=(
  [debian]='apt-get install -y -qq ca-certificates openssl iproute2'
  [ubuntu]='apt-get install -y -qq ca-certificates openssl iproute2'
  [arch]='pacman -S --noconfirm --needed openssl iproute2 ca-certificates'
  [fedora]='dnf install -y -q openssl iproute ca-certificates'
)
declare -A PING_TRUST=(
  [debian]='install -m 644 /tmp/skvpn-probe.crt /usr/local/share/ca-certificates/skvpn-probe.crt && update-ca-certificates -f'
  [ubuntu]='install -m 644 /tmp/skvpn-probe.crt /usr/local/share/ca-certificates/skvpn-probe.crt && update-ca-certificates -f'
  [arch]='install -m 644 /tmp/skvpn-probe.crt /etc/ca-certificates/trust-source/anchors/skvpn-probe.crt && update-ca-trust'
  [fedora]='install -m 644 /tmp/skvpn-probe.crt /etc/pki/ca-trust/source/anchors/skvpn-probe.crt && update-ca-trust'
)

smoke() { # runs inside the container after a successful install
  local prefix="$1" out
  out=$("$prefix/bin/skvpn" 2>&1 || true)
  grep -qF 'usage: skvpn' <<<"$out"
  "$prefix/bin/skvpn" --version | grep -qxF "skvpn $(cat VERSION)"
  # No jq in these images; python3 is a preflight dependency, so it is what reads JSON
  python3 - "$SPLIT_ZONE" <<'EOF'
import json, sys
split_zone = sys.argv[1]
base = json.load(open("/etc/sing-box/base.d/00-base.json"))
rules = base["route"]["rules"]
assert {"process_name": ["curl"], "outbound": "direct"} in rules, rules
assert {"process_path_regex": ["^/opt/[^/]*/bin/tor$"], "outbound": "direct"} in rules, rules
assert {"ip_cidr": ["10.99.0.0/16"], "outbound": "direct"} in rules, rules
assert {"domain_suffix": [split_zone], "outbound": "direct"} in rules, rules
dns = base["dns"]["rules"]
assert {"process_name": ["curl"], "action": "route", "server": "bootstrap"} in dns, dns
assert {"domain_suffix": [split_zone], "action": "route", "server": "bootstrap"} in dns, dns
EOF
  # The declared list is what `split ls` reads back, marked as not its own
  "$prefix/bin/skvpn" split ls | grep -qE '^  name +curl +declared$'
  "$prefix/bin/skvpn" split ls | grep -qE '^  path +/opt/\*/bin/tor +declared$'
  "$prefix/bin/skvpn" split ls | grep -qE '^  domain +ubuntu\.com +declared$'
  test -f /etc/systemd/system/sing-box@.service.d/skvpn.conf
  grep -qx "ExecStartPost=$prefix/lib/skvpn/nft-bypass apply --docker --tailscale --syncthing" \
    /etc/systemd/system/sing-box@.service.d/skvpn.conf
  grep -qx "ExecStopPost=$prefix/lib/skvpn/nft-bypass hold --if-failed --docker --tailscale --syncthing" \
    /etc/systemd/system/sing-box@.service.d/skvpn.conf
  grep -qx "ExecStart=$prefix/lib/skvpn/nft-bypass %i --docker --tailscale --syncthing" \
    /etc/systemd/system/skvpn-nft@.service
  grep -qx 'ConditionPathExists=!/sys/class/net/skvpn-tun' /etc/systemd/system/skvpn-guard.service
  # The distribution's own sing-box has to accept the guard laid over the base
  sing-box check -C /etc/sing-box/base.d -c /etc/sing-box/guard.json
  # The installed CLI finds policy.json under share/, and the phone config it builds from
  # this host — the guard as a Direct mode included — passes the same sing-box
  install -m 640 -g sing-box /dev/stdin /etc/sing-box/profiles/EXPORTED.json <<'EOF'
{"outbounds":[{"type":"direct","tag":"proxy"}]}
EOF
  "$prefix/bin/skvpn" export --sfa >/tmp/skvpn-phone.json
  grep -q '"clash_mode": "Direct"' /tmp/skvpn-phone.json
  sing-box check -c /tmp/skvpn-phone.json
  "$prefix/bin/skvpn" export EXPORTED >/tmp/skvpn-exported.json
  sing-box check -c /tmp/skvpn-exported.json
  rm -f /etc/sing-box/profiles/EXPORTED.json
}

# The imperative layer, written before the fixture sing-box starts so it reads the file
# like a restarted instance would; the merge itself is the real -C, checked by the real
# sing-box below. python3 by resolved path — the wildcard form, so that field is on the
# wire too — while bash stays unlisted as the control
split_setup() {
  local prefix="$1" python_dir python_bin out
  python_bin=$(readlink -f "$(command -v python3)")
  python_dir=$(dirname "$python_bin")
  out=$("$prefix/bin/skvpn" split add path "$python_dir/python3*")
  grep -qF 'takes effect on the next' <<<"$out"
  test -f /etc/sing-box/base.d/70-split.json
  "$prefix/bin/skvpn" split ls | grep -qF "  path  $python_dir/python3*"
}

# auto_redirect accepts TCP before sing-box selects an outbound. Check the server response
split_request() {
  # shellcheck disable=SC2016 # The child Bash expands its own arguments
  timeout 15 bash -c '
    exec 3<>"/dev/tcp/$1/80" || exit 1
    printf "%s" "$2" >&3
    read -t 10 -r line <&3 && [[ "$line" == "$3"* ]]
  ' _ "$SPLIT_ADDRESS" "$1" "$2" 2>/dev/null
}

split_smoke() {
  local url="http://$SPLIT_ADDRESS/" resolved address
  timeout 30 curl --noproxy '*' -fsSI "$url" >/dev/null || {
    echo "  !! the process name rule blocked curl" >&2
    return 1
  }
  timeout 30 python3 -c '
import sys, urllib.request
client = urllib.request.build_opener(urllib.request.ProxyHandler({}))
assert client.open(sys.argv[1], timeout=20).status == 204
' "$url" || return 1

  local head blind=$'SKVPN\n'
  printf -v head 'HEAD / HTTP/1.0\r\nHost: %s\r\n\r\n' "$SPLIT_HOST"
  split_request "$head" 'HTTP/1.0 204 ' || {
    echo "  !! an unlisted process got no answer with a split Host header" >&2
    return 1
  }
  if split_request "$blind" OK; then
    echo "  !! an unlisted process got an answer before the DNS lookup" >&2
    return 1
  fi
  # Force DNS on the client so sing-box sees the answer from its local resolver
  if ! resolved=$(timeout 15 getent -s dns ahostsv4 "$SPLIT_HOST"); then
    echo "  !! DNS returned no answer for $SPLIT_HOST" >&2
    return 1
  fi
  read -r address _ <<<"$resolved"
  [[ "$address" == "$SPLIT_ADDRESS" ]] || return 1
  split_request "$blind" OK || {
    echo "  !! a nameless connection got no answer after the DNS lookup" >&2
    return 1
  }
}

probe_link() {
  local peer="$1" subnet="$2" target="$3"
  ip link add "${peer}0" type veth peer name "${peer}1" netns skvpn-probe
  ip addr add "$subnet.1/30" dev "${peer}0"
  ip link set "${peer}0" up
  ip -n skvpn-probe addr add "$subnet.2/30" dev "${peer}1"
  ip -n skvpn-probe addr add "$target/32" dev "${peer}1"
  ip -n skvpn-probe link set "${peer}1" up
}

probe_server() {
  local split_subnet=10.99.250 ping_subnet=10.99.251
  ip netns add skvpn-probe
  ip -n skvpn-probe link set lo up
  probe_link skvpn-split "$split_subnet" "$SPLIT_ADDRESS"
  probe_link skvpn-ping "$ping_subnet" "$PING_ADDRESS"
  ip -n skvpn-probe addr add "$MARK_ADDRESS/32" dev skvpn-split1
  # The TUN uses the default interface. The ping probe must select the other interface
  ip route add default via "$split_subnet.2" dev skvpn-split0
  ip route add "$PING_ADDRESS/32" via "$ping_subnet.2" dev skvpn-ping0
  printf '%s %s\n' "$SPLIT_ADDRESS" "$SPLIT_HOST" "$PING_ADDRESS" "$PING_HOST" >>/etc/hosts
  # A certificate the probe's own TLS stack accepts: the delay test verifies the target
  # like any https client, so a self-signed leaf is an error and the exit reads as dead.
  # One self-signed CA that is also the leaf keeps it to one file
  openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=$PING_HOST" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "subjectAltName=DNS:$PING_HOST" \
    -keyout /tmp/skvpn-probe.key -out /tmp/skvpn-probe.crt >/dev/null 2>&1
  cat >/tmp/skvpn-probe.py <<'PY'
import http.server, ssl, sys, threading

class Answer(http.server.BaseHTTPRequestHandler):
    def parse_request(self):
        if self.raw_requestline == b"SKVPN\n":
            self.wfile.write(b"OK\n")
            return False
        return super().parse_request()

    def do_HEAD(self):
        self.send_response(204)
        self.end_headers()

    do_GET = do_HEAD

    def log_message(self, *args):
        pass

plain = http.server.ThreadingHTTPServer((sys.argv[1], 80), Answer)
secure = http.server.ThreadingHTTPServer(("0.0.0.0", 443), Answer)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain("/tmp/skvpn-probe.crt", "/tmp/skvpn-probe.key")
secure.socket = context.wrap_socket(secure.socket, server_side=True)
threading.Thread(target=plain.serve_forever, daemon=True).start()
secure.serve_forever()
PY
  ip netns exec skvpn-probe python3 /tmp/skvpn-probe.py "$SPLIT_ADDRESS" \
    >/tmp/skvpn-probe.log 2>&1 &
  for _ in {1..50}; do
    if ip netns exec skvpn-probe timeout 1 bash -c \
      "exec 3<>/dev/tcp/$SPLIT_ADDRESS/80 4<>/dev/tcp/$PING_ADDRESS/443" 2>/dev/null; then
      return 0
    fi
    sleep 0.1
  done
  cat /tmp/skvpn-probe.log >&2
  return 1
}

# DIRECT needs the probe socket mark to cross the blocking TUN. BLOCK cannot answer
ping_smoke() {
  local prefix="$1" out
  install -m 640 -g sing-box /dev/stdin /etc/sing-box/profiles/DIRECT.json <<'EOF'
{"outbounds":[{"type":"direct","tag":"proxy"}]}
EOF
  install -m 640 -g sing-box /dev/stdin /etc/sing-box/profiles/BLOCK.json <<'EOF'
{"outbounds":[{"type":"block","tag":"proxy"}]}
EOF
  "$prefix/bin/skvpn" ping set "https://$PING_HOST/" | grep -qF 'stored'
  # The probe verifies the target like any https client: the certificate is trusted
  # before it is started, or the exit reads as dead for a reason that is not the bypass
  bash -c "${PING_TRUST[$distro]}" >/dev/null || return 1
  out=$("$prefix/bin/skvpn" ping 2>&1) || {
    printf '%s\n' "$out" >&2
    return 1
  }
  printf '%s\n' "$out"
  grep -qE '^   DIRECT .* [0-9]+ ms$' <<<"$out" || return 1
  grep -qE '^   BLOCK .* (unreachable|timeout)$' <<<"$out" || return 1
  # Use an unlisted interpreter and a target with no split rule or specific route
  cp "$(readlink -f "$(command -v python3)")" /tmp/py
  mark_test='import socket, ssl, sys
sock = socket.socket()
if sys.argv[1] == "yes":
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_MARK, 0x2024)
sock.settimeout(20)
sock.connect((sys.argv[2], 443))
with ssl.create_default_context().wrap_socket(sock, server_hostname=sys.argv[3]) as tls:
    tls.sendall(b"HEAD / HTTP/1.0\r\n\r\n")
    with tls.makefile("rb") as response:
        assert response.readline().startswith(b"HTTP/1.0 204 ")'
  if ! timeout 30 /tmp/py -c "$mark_test" yes "$MARK_ADDRESS" "$PING_HOST"; then
    echo "  !! a marked socket could not leave the active TUN" >&2
    return 1
  fi
  if timeout 30 /tmp/py -c "$mark_test" no "$MARK_ADDRESS" "$PING_HOST" 2>/dev/null; then
    echo "  !! a socket without the mark left the active TUN past the block" >&2
    return 1
  fi
  rm -f /etc/sing-box/profiles/DIRECT.json /etc/sing-box/profiles/BLOCK.json
}

# Match the unit's privileges. Root would mask a failure in process detection
SERVICE_CAPS=+net_admin,+net_raw,+net_bind_service,+sys_ptrace,+dac_read_search

start_blocking_tun() {
  printf '%s\n' '{"outbounds":[{"type":"block","tag":"proxy"}]}' >/tmp/skvpn-block-profile.json
  sing-box check -C /etc/sing-box/base.d -c /tmp/skvpn-block-profile.json
  install -d -o sing-box -g sing-box /tmp/skvpn-sing-box
  chmod 644 /tmp/skvpn-block-profile.json
  setpriv --reuid=sing-box --regid=sing-box --init-groups \
    --inh-caps="$SERVICE_CAPS" --ambient-caps="$SERVICE_CAPS" \
    sing-box -D /tmp/skvpn-sing-box -C /etc/sing-box/base.d \
    -c /tmp/skvpn-block-profile.json run >/tmp/skvpn-sing-box.log 2>&1 &
  sing_box_pid=$!
  for _ in {1..50}; do
    ip link show dev skvpn-tun >/dev/null 2>&1 && return 0
    kill -0 "$sing_box_pid" 2>/dev/null || break
    sleep 0.1
  done
  cat /tmp/skvpn-sing-box.log >&2
  return 1
}

say() { printf '\n  -- %s\n' "$1"; }

routing_smoke() {
  local prefix="$1" sing_box_pid
  ip link set lo up
  probe_server
  start_blocking_tun
  setpriv --reuid=sing-box --regid=sing-box --init-groups \
    --inh-caps="$SERVICE_CAPS" --ambient-caps="$SERVICE_CAPS" \
    env NFT="$(command -v nft)" "$prefix/lib/skvpn/nft-bypass" apply --docker --tailscale --syncthing
  say "split entries leave past the blocking TUN, an unlisted process does not"
  split_smoke || return 1
  say "skvpn ping measures outside the active TUN, through the distribution's sing-box"
  ping_smoke "$prefix" || return 1
  kill "$sing_box_pid"
  wait "$sing_box_pid" 2>/dev/null || true
}

dind_smoke() {
  local prefix="$1"
  local docker_host="unix:///run/skvpn-dind.sock"
  local dockerd_pid="" sing_box_pid=""
  local -a firewall_backend=()

  dind_cleanup() {
    local pid
    for pid in "$sing_box_pid" "$dockerd_pid"; do
      [[ -n "$pid" ]] || continue
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
    done
  }
  trap dind_cleanup RETURN

  if dockerd --help 2>&1 | grep -q -- '--firewall-backend'; then
    firewall_backend=(--firewall-backend=nftables)
  fi

  dockerd \
    --host "$docker_host" \
    --data-root /var/lib/skvpn-dind \
    --exec-root /run/skvpn-dind \
    --pidfile /run/skvpn-dind.pid \
    --storage-driver vfs \
    "${firewall_backend[@]}" \
    --bip 10.250.0.1/24 \
    --default-address-pool base=10.250.0.0/16,size=24 \
    >/tmp/skvpn-dockerd.log 2>&1 &
  dockerd_pid=$!

  for _ in {1..100}; do
    DOCKER_HOST=$docker_host docker info >/dev/null 2>&1 && break
    kill -0 "$dockerd_pid" 2>/dev/null || {
      cat /tmp/skvpn-dockerd.log >&2
      return 1
    }
    sleep 0.1
  done
  DOCKER_HOST=$docker_host docker info >/dev/null
  DOCKER_HOST=$docker_host docker pull -q ubuntu:latest >/dev/null ||
    DOCKER_HOST=$docker_host docker pull -q ubuntu:latest >/dev/null

  local caps="$SERVICE_CAPS"
  start_blocking_tun

  # The units' ExecStartPost, under the unit's identity: not root, only its capabilities
  say "the bypass script inserts every rule as the service user"
  setpriv --reuid=sing-box --regid=sing-box --init-groups \
    --inh-caps="$caps" --ambient-caps="$caps" \
    env NFT="$(command -v nft)" "$prefix/lib/skvpn/nft-bypass" apply --docker --tailscale --syncthing
  [[ "$(nft list table inet sing-box | grep -c 'comment "skvpn: ')" == 8 ]] || {
    nft list table inet sing-box >&2
    return 1
  }

  # The resolver is named: the engine would otherwise copy the observer's (PITFALLS.md)
  DOCKER_HOST=$docker_host docker run --rm --dns 1.1.1.1 ubuntu:latest bash -euc '
    for attempt in 1 2; do
      rm -rf /var/lib/apt/lists/* /tmp/ca-certificates_*.deb
      if apt-get update && cd /tmp && apt-get download ca-certificates &&
        compgen -G "ca-certificates_*.deb" >/dev/null; then
        exit 0
      fi
      sleep 3
    done
    exit 1
  '

  say "the guard refuses its zone by name and by TLS name, and lets the rest out"
  kill "$sing_box_pid"
  wait "$sing_box_pid" 2>/dev/null || true
  sing_box_pid=""
  for _ in {1..50}; do
    [[ -e /sys/class/net/skvpn-tun ]] || nft list table inet sing-box >/dev/null 2>&1 || break
    sleep 0.1
  done
  # Looked up with no TUN, so the TLS case below can reach the guard without DNS
  local guarded_ip
  read -r guarded_ip _ < <(getent ahostsv4 example.org)
  [[ -n "$guarded_ip" ]] || return 1
  setpriv --reuid=sing-box --regid=sing-box --init-groups \
    --inh-caps="$caps" --ambient-caps="$caps" \
    sing-box -D /tmp/skvpn-sing-box -C /etc/sing-box/base.d \
    -c /etc/sing-box/guard.json run >/tmp/skvpn-guard.log 2>&1 &
  sing_box_pid=$!
  # The unit's ExecStartPost, as above: it waits for the auto_redirect chains, which
  # sing-box adds after the TUN, and the unit counts as started only once it returns
  setpriv --reuid=sing-box --regid=sing-box --init-groups \
    --inh-caps="$caps" --ambient-caps="$caps" \
    env NFT="$(command -v nft)" "$prefix/lib/skvpn/nft-bypass" apply --docker --tailscale --syncthing || {
    cat /tmp/skvpn-guard.log >&2
    return 1
  }
  # curl is a declared split name, and a split entry leaves before the guard by design;
  # the same binary under another name is the unlisted client
  cp "$(command -v curl)" /tmp/fetch
  if timeout 20 /tmp/fetch -fsS -o /dev/null https://example.org/ 2>/dev/null; then
    echo "  !! a guarded zone still resolved" >&2
    cat /tmp/skvpn-guard.log >&2
    return 1
  fi
  if timeout 20 /tmp/fetch -fsS -o /dev/null --resolve "example.org:443:$guarded_ip" https://example.org/ 2>/dev/null; then
    echo "  !! a guarded zone still connected by its TLS name" >&2
    cat /tmp/skvpn-guard.log >&2
    return 1
  fi
  timeout 30 /tmp/fetch -fsS -o /dev/null https://deb.debian.org/ ||
    timeout 30 /tmp/fetch -fsS -o /dev/null https://deb.debian.org/ || {
    echo "  !! the guard refused a site nobody listed" >&2
    return 1
  }

  # As ExecStopPost runs it after a crash: the unit's identity, systemd's SERVICE_RESULT,
  # and no sing-box left. A live one would still take TCP: auto_redirect sends it to
  # sing-box's port before the hold sees it, which is the tunnel, not a leak
  say "a hold refuses the host's traffic until the bypass step lets it go"
  kill "$sing_box_pid"
  wait "$sing_box_pid" 2>/dev/null || true
  sing_box_pid=""
  for _ in {1..50}; do
    [[ -e /sys/class/net/skvpn-tun ]] || nft list table inet sing-box >/dev/null 2>&1 || break
    sleep 0.1
  done
  setpriv --reuid=sing-box --regid=sing-box --init-groups \
    --inh-caps="$caps" --ambient-caps="$caps" \
    env NFT="$(command -v nft)" SERVICE_RESULT=success \
    "$prefix/lib/skvpn/nft-bypass" hold --if-failed --docker --tailscale --syncthing
  if nft list table inet skvpn-hold >/dev/null 2>&1; then
    echo "  !! a unit stopped on purpose held the network" >&2
    return 1
  fi
  setpriv --reuid=sing-box --regid=sing-box --init-groups \
    --inh-caps="$caps" --ambient-caps="$caps" \
    env NFT="$(command -v nft)" SERVICE_RESULT=exit-code \
    "$prefix/lib/skvpn/nft-bypass" hold --if-failed --docker --tailscale --syncthing
  if timeout 20 /tmp/fetch -fsS -o /dev/null https://deb.debian.org/ 2>/dev/null; then
    echo "  !! a held network still let a client out" >&2
    nft list table inet skvpn-hold >&2
    return 1
  fi
  # Refused by the hold itself, not lost to some other failure on the way
  nft list table inet skvpn-hold | grep -qE 'counter packets [1-9]' || {
    echo "  !! the client failed, but not on the hold's reject" >&2
    nft list table inet skvpn-hold >&2
    return 1
  }
  # The restart: sing-box comes back under the hold, and its bypass step lets it go
  setpriv --reuid=sing-box --regid=sing-box --init-groups \
    --inh-caps="$caps" --ambient-caps="$caps" \
    sing-box -D /tmp/skvpn-sing-box -C /etc/sing-box/base.d \
    -c /etc/sing-box/guard.json run >/tmp/skvpn-guard.log 2>&1 &
  sing_box_pid=$!
  setpriv --reuid=sing-box --regid=sing-box --init-groups \
    --inh-caps="$caps" --ambient-caps="$caps" \
    env NFT="$(command -v nft)" "$prefix/lib/skvpn/nft-bypass" apply --docker --tailscale --syncthing || {
    cat /tmp/skvpn-guard.log >&2
    return 1
  }
  if nft list table inet skvpn-hold >/dev/null 2>&1; then
    echo "  !! the bypass step left the hold in place" >&2
    return 1
  fi
  timeout 30 /tmp/fetch -fsS -o /dev/null https://deb.debian.org/ ||
    timeout 30 /tmp/fetch -fsS -o /dev/null https://deb.debian.org/ || {
    echo "  !! the network stayed shut after the hold went" >&2
    return 1
  }

  dind_cleanup
  trap - RETURN
}

# ======================================================================================
# host half: find an engine, pull fresh, re-execute this script inside the container
# ======================================================================================

if [[ "${1:-}" == "--routing-smoke" ]]; then
  if [[ "$$" != 1 ]]; then
    echo "tests/distro.sh: --routing-smoke requires the test namespaces" >&2
    exit 2
  fi
  distro="$2"
  routing_smoke "$3"
  exit
fi

if [[ "${1:-}" != "--inside" ]]; then
  engine=""
  for candidate in "${CONTAINER_ENGINE:-}" docker podman; do
    [[ -n "$candidate" ]] || continue
    if command -v "$candidate" >/dev/null && "$candidate" info >/dev/null 2>&1; then
      engine="$candidate"
      break
    fi
  done
  if [[ -z "$engine" ]]; then
    echo "tests/distro.sh: needs a working docker or podman" >&2
    exit 1
  fi

  wanted=("$@")
  ((${#wanted[@]})) || wanted=(debian ubuntu arch fedora)

  fails=0
  for distro in "${wanted[@]}"; do
    image="${IMAGE[$distro]:-}"
    if [[ -z "$image" ]]; then
      echo "tests/distro.sh: no such distribution: $distro" >&2
      exit 1
    fi
    printf '\n== %s (%s)\n' "$distro" "$image"
    # One retry on the pull: a mirror hiccup is not a verdict on anything
    "$engine" pull -q "$image" >/dev/null || "$engine" pull -q "$image" >/dev/null
    # The checkout goes in read-only — the run must not be able to edit it. The resolver
    # is named because the engine would otherwise copy the observer's (PITFALLS.md)
    if ! "$engine" run --rm --privileged --dns 1.1.1.1 -v "$REPO:/src:ro" "$image" \
      bash /src/tests/distro.sh --inside "$distro"; then
      printf '  %s: FAILED\n' "$distro"
      fails=$((fails + 1))
    else
      printf '  %s: passed\n' "$distro"
    fi
  done
  ((fails)) && exit 1
  echo
  echo "all distributions passed"
  exit 0
fi

# ======================================================================================
# container half
# ======================================================================================

distro="$2"
[[ -z "${TOR_FLAGS[$distro]}" ]] || INSTALL_FLAGS+=("${TOR_FLAGS[$distro]}")

die() {
  printf '  !! %s\n' "$1" >&2
  exit 1
}

# The documented equivalent of `paru -S <pkgs>`, for the one arm whose printed line cannot
# run: paru itself lives in the AUR, so a base container has no way to have it. base-devel,
# a throwaway builder (makepkg refuses root), the PKGBUILD's own depends and makedepends
# installed by pacman, the keys of its validpgpkeys imported so makepkg verifies the signed
# source instead of skipping the check, makepkg without -si, then pacman -U as root
aur_install() {
  pacman -S --noconfirm --needed base-devel git >/dev/null
  id builder >/dev/null 2>&1 || useradd -m builder
  local pkg dir deps key keys
  for pkg in "$@"; do
    dir=/home/builder/$pkg
    runuser -u builder -- git clone --depth 1 "https://aur.archlinux.org/$pkg.git" "$dir"
    deps=$(runuser -u builder -- bash -c \
      "cd '$dir' && source PKGBUILD >/dev/null 2>&1; echo \"\${makedepends[*]:-} \${depends[*]:-}\"")
    local dep_list=()
    read -ra dep_list <<<"$deps"
    if ((${#dep_list[@]})); then
      pacman -S --noconfirm --needed "${dep_list[@]}" >/dev/null
    fi
    keys=$(runuser -u builder -- bash -c \
      "cd '$dir' && source PKGBUILD >/dev/null 2>&1; echo \"\${validpgpkeys[*]:-}\"")
    for key in $keys; do
      runuser -u builder -- gpg --batch --keyserver hkps://keyserver.ubuntu.com --recv-keys "$key" ||
        runuser -u builder -- gpg --batch --keyserver hkps://keys.openpgp.org --recv-keys "$key" ||
        return 1
    done
    runuser -u builder -- bash -c "cd '$dir' && makepkg --noconfirm" >/dev/null || return 1
    pacman -U --noconfirm "$dir"/*.pkg.tar* >/dev/null
  done
}

say "bootstrap ($distro)"
bash -c "${BOOTSTRAP[$distro]}" >/dev/null

# The checkout is mounted read-only; work on a copy a package manager cannot be blamed for
cp -r /src /work
cd /work

prefix=/usr/local
bin_path="$prefix/bin/skvpn"
share_dir="$prefix/share/skvpn"

say "a relative PREFIX is rejected"
! PREFIX=usr ./install.sh "${INSTALL_FLAGS[@]}" >/dev/null 2>&1 ||
  die "install.sh accepted a relative PREFIX"

say "install, running the printed guidance when the preflight refuses"
rc=0
out=$(./install.sh "${INSTALL_FLAGS[@]}" 2>&1) || rc=$?
if ((rc != 0)); then
  # The refusal must be complete and clean: name what is missing, write nothing
  printf '%s\n' "$out" | grep -q 'missing dependencies' ||
    die "the refusal did not say what is missing: $out"
  [[ ! -e "$bin_path" && ! -e "$share_dir" && ! -e /etc/sing-box ]] ||
    die "a refused install left files behind"
  printf '%s\n' "$out" | grep -qE 'command not found|: line [0-9]' &&
    die "the preflight listed what is missing and then carried on: $out"

  # Runnable guidance lines are `  $ command`; they are run exactly as printed.
  # Non-interactivity is arranged around the command — DEBIAN_FRONTEND, yes on stdin —
  # never inside it: the printed line has no -y because a human reads it
  commands=$(printf '%s\n' "$out" | sed -n 's/^  \$ //p')
  if [[ -z "$commands" ]]; then
    echo "::notice title=skvpn distro test::SKIP on $distro — guidance is manual-only"
    printf '  SKIP: no runnable guidance on %s\n' "$distro"
    exit 0
  fi
  # The container is root and none of these images ships sudo. Answered with a shim, not
  # by editing the line: a sudo can sit mid-pipeline (| sudo tee) where stripping a
  # prefix cannot reach, and an edited line is no longer the line the reader was given
  if ! command -v sudo >/dev/null; then
    printf '#!/bin/sh\nexec "$@"\n' >/usr/local/bin/sudo
    chmod +x /usr/local/bin/sudo
  fi
  export DEBIAN_FRONTEND=noninteractive
  while IFS= read -r cmd; do
    printf '  running printed guidance: %s\n' "$cmd"
    # yes answers "y" to [Y/n]-style prompts; dnf treats an empty answer as No. Fed by
    # process substitution, not a pipe: pipefail would turn yes's own SIGPIPE death —
    # normal for a command that never reads stdin — into a failed pipeline
    case "$cmd" in
      "paru -S "*)
        read -ra aur_pkgs <<<"${cmd#paru -S }"
        aur_install "${aur_pkgs[@]}" || die "the AUR build failed for: $cmd"
        ;;
      *)
        bash -c "$cmd" < <(yes 2>/dev/null) || die "printed guidance failed: $cmd"
        ;;
    esac
  done <<<"$commands"

  say "install succeeds once the guidance has been followed"
  ./install.sh "${INSTALL_FLAGS[@]}" || die "install failed after following the guidance"
else
  echo "  (every dependency was already present — the refusal path ran elsewhere)"
fi

say "the installed tool answers"
[[ -e "$bin_path" ]] || die "no $bin_path after install"
[[ -f "$share_dir/install-manifest" ]] || die "no install-manifest after install"
version_out=$("$bin_path" --version)
[[ "$version_out" == "skvpn $(cat VERSION)" ]] ||
  die "--version does not match VERSION: $version_out"
./install.sh --help >/dev/null || die "--help failed"
smoke "$prefix" || die "smoke test failed"

if [[ -n "${TOR_FLAGS[$distro]}" ]]; then
  say "the distribution's sing-box and tor accept the Tor configuration"
  # The fake range, the user rule and the DNSPort server are fields an older sing-box
  # would refuse, and then the whole base with them
  sing-box check -C /etc/sing-box/base.d -c /etc/sing-box/tor.json ||
    die "sing-box refused the base with the tor profile"
  # Tor refuses UseBridges with no bridge, and the CLI writes them only on request: one in
  # Moat's file and one in the own file, so this Tor reads the whole directory
  mkdir -p /var/lib/skvpn/tor-bridges.d
  printf 'Bridge obfs4 192.0.2.1:443 0123456789ABCDEF0123456789ABCDEF01234567 cert=AAAA iat-mode=0\n' \
    >/var/lib/skvpn/tor-bridges.d/moat.conf
  printf 'Bridge obfs4 192.0.2.2:443 0123456789ABCDEF0123456789ABCDEF01234568 cert=BBBB iat-mode=0\n' \
    >/var/lib/skvpn/tor-bridges.d/own.conf
  tor --verify-config -f /etc/sing-box/torrc >/dev/null || die "tor refused the torrc"
  [[ "$(tor --dump-config short -f /etc/sing-box/torrc 2>/dev/null | grep -c '^Bridge ')" == 2 ]] ||
    die "tor did not read both bridge files"
  rm -r /var/lib/skvpn/tor-bridges.d
fi

bash -c "${PING_DEPS[$distro]}" >/dev/null
split_setup "$prefix"
# Give the fixture its own default route. The PID namespace confines both test servers
unshare --net --mount --pid --fork --mount-proc \
  bash "$HERE/distro.sh" --routing-smoke "$distro" "$prefix"

say "Docker-in-Docker reaches Ubuntu repositories through the active TUN"
bash -c "${DIND_INSTALL[$distro]}" >/dev/null
dind_smoke "$prefix"

say "uninstall removes exactly what the manifest names"
mapfile -t manifest_paths < <(grep -v '^#' "$share_dir/install-manifest")
./install.sh --uninstall "${UNINSTALL_FLAGS[@]}" || die "--uninstall failed"
for path in "${manifest_paths[@]}"; do
  [[ ! -e "$path" && ! -L "$path" ]] || die "uninstall left $path behind"
done
[[ ! -e "$share_dir" ]] || die "uninstall left $share_dir behind"
# State outlives the install, like the profiles and the subscription
[[ -f /etc/sing-box/base.d/70-split.json ]] || die "uninstall took the imperative split list with it"

say "a second uninstall is quiet and succeeds"
./install.sh --uninstall "${UNINSTALL_FLAGS[@]}" >/dev/null || die "uninstall is not idempotent"

echo
echo "  $distro: full cycle passed"
