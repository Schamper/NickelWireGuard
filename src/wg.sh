#!/bin/sh
# WireGuard for NickelMenu, using wireguard-go (userspace).
#
# No args:  show status, run again within $win seconds to connect/disconnect.
# Args:     up | down | status | toggle (handy over SSH).
#
# wg0.conf is a regular wg-quick style config. Of the wg-quick extras only
# Address, DNS, MTU and Table = off are used, PreUp/PostUp etc. never run.

dir=/mnt/onboard/.adds/wg
iface=wg0
conf=$dir/$iface.conf
sock=/var/run/wireguard/$iface.sock
run=/tmp/wg
log=$run/log
win=10

PATH=$dir/bin:$PATH
export PATH
umask 077
set -f
mkdir -p "$run"

die() { echo "$*"; exit 1; }
fail() { down; die "$@"; }

is_up() { [ -d "/sys/class/net/$iface" ]; }

# "wg": the config without the wg-quick extras, which is what `wg setconf`
# accepts. "extras": only those, as "key value value ...".
parse() {
    awk -v want="$1" '
        { sub(/\r$/, ""); sub(/#.*/, "") }
        /^[ \t]*\[/ {
            sec = tolower($0); gsub(/[ \t]/, "", sec)
            if (want == "wg") print
            next
        }
        {
            k = $0; sub(/=.*/, "", k); gsub(/[ \t]/, "", k); k = tolower(k)
            extra = sec == "[interface]" &&
                k ~ /^(address|dns|mtu|table|preup|postup|predown|postdown|saveconfig)$/
        }
        want == "wg" && !extra { print }
        want == "extras" && extra {
            v = $0; sub(/^[^=]*=/, "", v); gsub(/[ \t]/, "", v); gsub(/,/, " ", v)
            print k, v
        }
    ' "$conf"
}

load() {
    [ -f "$conf" ] || die "No config at $conf."
    addrs='' dns='' mtu='' table=''
    while read -r k v; do
        case $k in
            address) addrs="$addrs $v" ;;
            dns) dns="$dns $v" ;;
            mtu) mtu=$v ;;
            table) table=$v ;;
        esac
    done <<EOF
$(parse extras)
EOF
    [ -n "$addrs" ] || die "No Address in $conf."
    for a in $addrs; do
        case $a in *[!0-9a-fA-F.:/]*) die "Bad Address: $a" ;; esac
    done
    for n in $dns; do
        case $n in *[!0-9a-zA-Z.:-]*) die "Bad DNS: $n" ;; esac
    done
    case $mtu in *[!0-9]*) die "Bad MTU: $mtu" ;; esac
}

resolv() {
    s=
    for n in $dns; do
        case $n in
            *:*) echo "nameserver $n" ;;
            *[!0-9.]*) s="$s $n" ;;
            *) echo "nameserver $n" ;;
        esac
    done
    if [ -n "$s" ]; then echo "search$s"; fi
}

# Pin the endpoints to the Wi-Fi gateway so the tunnel's own packets stay out
# of the tunnel, and point DNS at the tunnel. A Wi-Fi reconnect undoes both,
# so the monitor keeps calling this.
fix() {
    # shellcheck disable=SC2046
    set -- $(ip route | awk '$1 == "default" && $2 == "via" {
        for (i = 3; i < NF; i++) if ($i == "dev") print $3, $(i + 1)
        exit
    }')
    if [ $# -eq 2 ]; then
        for e in $(wg show "$iface" endpoints | awk '{
            sub(/:[0-9]+$/, "", $2); if ($2 ~ /^[0-9.]+$/) print $2
        }'); do
            ip route replace "$e" via "$1" dev "$2" 2>>"$log" || continue
            grep -qx "$e" "$run/endpoints" 2>/dev/null || echo "$e" >> "$run/endpoints"
        done
    fi
    if [ -f "$run/resolv" ] && [ "$(cat "$run/resolv")" != "$(cat /etc/resolv.conf)" ]; then
        cp /etc/resolv.conf "$run/resolv.orig"
        cat "$run/resolv" > /etc/resolv.conf
    fi
}

monitor() {
    while is_up; do
        sleep 15
        fix
    done
}

# Routes from AllowedIPs. A default route is split in two halves so the
# DHCP-managed one stays untouched. IPv6 is best effort, without an IPv6
# Address this still keeps IPv6 traffic from bypassing the tunnel.
routes() {
    for r in $(wg show "$iface" allowed-ips | cut -f2-); do
        case $r in
            0.0.0.0/0) set -- 0.0.0.0/1 128.0.0.0/1 ;;
            ::/0) set -- ::/1 8000::/1 ;;
            */*) set -- "$r" ;;
            *) continue ;;
        esac
        for d; do
            ip route add "$d" dev "$iface" 2>>"$log" ||
                case $d in *:*) ;; *) echo "Could not add route $d." ;; esac
        done
    done
}

up() {
    load
    down
    ip route | grep -q '^default' || die "Wi-Fi is not connected."

    if [ ! -c /dev/net/tun ]; then
        mkdir -p /dev/net && mknod /dev/net/tun c 10 200
    fi
    # wireguard-go daemonizes once the interface exists.
    if ! LOG_LEVEL=error wireguard-go "$iface" >>"$log" 2>&1; then
        grep -qw tun /proc/misc || die "This Kobo's kernel has no TUN support."
        die "wireguard-go failed, see $log."
    fi
    # Through a pipe, so the private key never lands in a file.
    parse wg | wg setconf "$iface" /proc/self/fd/0 2>>"$log" ||
        fail "Bad config, see $log."

    for a in $addrs; do
        ip addr add "$a" dev "$iface" 2>>"$log" ||
            case $a in *:*) ;; *) fail "Could not add address $a." ;; esac
    done
    ip link set dev "$iface" mtu "${mtu:-1420}" up 2>>"$log" ||
        fail "Could not bring $iface up."

    resolv > "$run/resolv"
    [ -s "$run/resolv" ] || rm -f "$run/resolv"
    fix
    [ "$table" = off ] || routes

    monitor </dev/null >/dev/null 2>&1 &
    echo $! > "$run/monitor"
}

down() {
    p=$(cat "$run/monitor" 2>/dev/null)
    if [ -n "$p" ] && grep -q wg.sh "/proc/$p/cmdline" 2>/dev/null; then
        kill "$p"
    fi
    if [ -f "$run/endpoints" ]; then
        while read -r e; do ip route del "$e" 2>/dev/null; done < "$run/endpoints"
    fi
    # Leave resolv.conf alone if DHCP has rewritten it since.
    if [ -f "$run/resolv.orig" ] && [ "$(cat "$run/resolv")" = "$(cat /etc/resolv.conf)" ]; then
        cat "$run/resolv.orig" > /etc/resolv.conf
    fi
    rm -f "$run/monitor" "$run/endpoints" "$run/resolv" "$run/resolv.orig"

    # wireguard-go quits when its socket is removed, taking the interface and
    # its routes with it.
    rm -f "$sock"
    for _ in 1 2 3; do
        is_up || return 0
        sleep 1
    done
    pkill -f "wireguard-go $iface"
    return 0
}

status() {
    if ! is_up; then
        echo "WireGuard is off."
        return
    fi
    ip addr show dev "$iface" | awk '
        $1 ~ /^inet/ && !/scope link/ { a = a s $2; s = ", " }
        END { print "WireGuard is on: " a "." }'
    wg show "$iface" dump | awk -v now="$(date +%s)" '
        function size(b, i) {
            for (i = 0; b >= 1024 && i < 3; i++) b /= 1024
            return i ? sprintf("%.1f %siB", b, substr("KMG", i, 1)) : b " B"
        }
        NR > 1 {
            t = now - $5
            if (!$5) print "No handshake yet."
            else if (t < 120) print "Handshake " t " s ago."
            else print "Handshake " int(t / 60) " min ago."
            print "Received " size($6) ", sent " size($7) "."
        }'
}

toggle() {
    if is_up; then down; else up; fi
    status
}

case $1 in
    up) up; status ;;
    down) down; status ;;
    status) status ;;
    toggle) toggle ;;
    "")
        now=$(date +%s)
        last=$(cat "$run/tap" 2>/dev/null)
        rm -f "$run/tap"
        case $last in "" | *[!0-9]*) last=0 ;; esac
        if [ $((now - last)) -le "$win" ]; then
            toggle
        else
            echo "$now" > "$run/tap"
            status
            echo
            if is_up; then act=disconnect; else act=connect; fi
            echo "Tap again within $win s to $act."
        fi
        ;;
    *) die "Usage: $0 [up|down|status|toggle]" ;;
esac
