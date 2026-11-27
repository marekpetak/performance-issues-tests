#!/usr/bin/env bash
# ──────────────────────────────────────────────────────────────────────
#  nobara-slowcheck.sh — "why is my PC / Firefox slow?" diagnostics
#  For Nobara (Fedora-based). READ-ONLY: changes nothing, needs no sudo.
#
#  Usage:   bash nobara-slowcheck.sh
#  Tip:     start Firefox first so its live usage is measured too.
#  Output:  colored report on screen + plain-text copy in the current dir.
# ──────────────────────────────────────────────────────────────────────

export LC_ALL=C

if [[ -t 1 ]]; then
  R=$'\e[31m' G=$'\e[32m' Y=$'\e[33m' B=$'\e[34m' C=$'\e[36m'
  BOLD=$'\e[1m' DIM=$'\e[2m' N=$'\e[0m'
else
  R='' G='' Y='' B='' C='' BOLD='' DIM='' N=''
fi
LOG="./nobara-slowcheck-$(date +%Y%m%d-%H%M%S).log"

SCORE=100 WARNS=0 CRITS=0
RECS=()

# ── helpers ──────────────────────────────────────────────────────────
have()    { command -v "$1" >/dev/null 2>&1; }
section() { printf '\n%s%s▌ %s%s\n' "$BOLD" "$B" "$1" "$N"; }
ok()      { printf '  %s✔%s %s\n' "$G" "$N" "$1"; }
info()    { printf '  %s•%s %s\n' "$C" "$N" "$1"; }
note()    { printf '    %s%s%s\n' "$DIM" "$1" "$N"; }
warn()    { printf '  %s⚠%s %s\n' "$Y" "$N" "$1"; ((WARNS++)); ((SCORE-=5));  [[ -n $2 ]] && RECS+=("$2"); }
crit()    { printf '  %s✖%s %s\n' "$R" "$N" "$1"; ((CRITS++)); ((SCORE-=15)); [[ -n $2 ]] && RECS+=("$2"); }
fgt()     { awk -v a="$1" -v b="$2" 'BEGIN{exit !(a+0 > b+0)}'; }      # float a > b
ms()      { awk -v s="$1" 'BEGIN{printf "%d", s*1000}'; }               # sec -> ms
gib()     { awk -v k="$1" 'BEGIN{printf "%.1f", k/1048576}'; }          # KiB -> GiB

banner() {
  printf '%s' "$BOLD$C"
  cat <<'EOF'
  ╔════════════════════════════════════════════════╗
  ║    Nobara Slow-Check  ·  system + Firefox      ║
  ╚════════════════════════════════════════════════╝
EOF
  printf '%s' "$N"
  note "Read-only scan, takes ~30 seconds. Nothing on your system is changed."
}

# ── 1. system ────────────────────────────────────────────────────────
check_system() {
  section "System"
  [[ -r /etc/os-release ]] && . /etc/os-release
  info "OS: ${PRETTY_NAME:-unknown}   Kernel: $(uname -r)"
  info "Desktop: ${XDG_CURRENT_DESKTOP:-?} on ${XDG_SESSION_TYPE:-?}   Uptime: $(uptime -p 2>/dev/null | sed 's/^up //')"
  local days; days=$(awk '{print int($1/86400)}' /proc/uptime)
  if (( days >= 7 )); then
    warn "No reboot for $days days" \
         "Reboot. Nobara updates kernel/Mesa/drivers often; long uptimes pile up leaks and half-applied updates."
  fi
  if have systemd-analyze; then
    local b; b=$(systemd-analyze 2>/dev/null | head -1 | sed 's/^Startup finished in //')
    [[ -n $b ]] && info "Last boot took: $b"
  fi
}

# ── 2. CPU & temps ───────────────────────────────────────────────────
check_cpu() {
  section "CPU & temperatures"
  local cores l1 l5 l15
  cores=$(nproc)
  read -r l1 l5 l15 _ < /proc/loadavg
  info "Load (1/5/15 min): $l1 / $l5 / $l15   on $cores CPU threads"
  if fgt "$l1" $((cores * 2)); then
    crit "CPU is heavily overloaded" "Something is hogging the CPU; see 'busiest processes' and close/kill it."
  elif fgt "$l1" "$cores"; then
    warn "CPU is busier than normal" "Check 'busiest processes'; background indexing/updates are common culprits."
  else
    ok "CPU load is normal"
  fi

  info "Busiest processes right now (1-second sample):"
  local topout hog="" pc pm cmd
  topout=$(top -b -n 2 -d 1 -o %CPU -w 512 2>/dev/null | awk '
      /^top -/ {f++}
      f==2 && $1 ~ /^[0-9]+$/ {
        cmd=$12; for (i=13;i<=NF;i++) cmd=cmd" "$i
        printf "%s|%s|%s\n", $9, $10, cmd
        if (++n==5) exit }')
  while IFS='|' read -r pc pm cmd; do
    [[ -z $pc ]] && continue
    printf '      %s%6s%% cpu  %5s%% mem%s  %s\n' "$DIM" "$pc" "$pm" "$N" "$cmd"
    fgt "$pc" 90 && [[ -z $hog ]] && hog="$cmd (${pc}%)"
  done <<< "$topout"
  [[ -n $hog ]] && warn "One process is maxing out a CPU core: $hog" \
                        "Investigate '$hog'; if it's a Firefox content process, open about:processes to find the tab."

  if have powerprofilesctl; then
    local prof; prof=$(powerprofilesctl get 2>/dev/null)
    if [[ $prof == power-saver ]]; then
      warn "Power profile is 'power-saver' (CPU is throttled on purpose)" \
           "Switch to balanced/performance: powerprofilesctl set balanced"
    elif [[ -n $prof ]]; then
      ok "Power profile: $prof"
    fi
  fi

  local maxt=0 t f
  for f in /sys/class/hwmon/hwmon*/temp*_input /sys/class/thermal/thermal_zone*/temp; do
    [[ -r $f ]] || continue
    t=$(cat "$f" 2>/dev/null); [[ $t =~ ^[0-9]+$ ]] || continue
    t=$(( t / 1000 ))
    (( t > maxt && t < 125 )) && maxt=$t
  done
  if (( maxt > 0 )); then
    if   (( maxt >= 90 )); then crit "Hottest sensor: ${maxt}°C, likely thermal throttling" "Clean fans/dust, check cooler/thermal paste; the CPU slows itself down when this hot."
    elif (( maxt >= 80 )); then warn "Hottest sensor: ${maxt}°C (warm)" "Keep an eye on cooling; sustained 80°C+ can trigger throttling."
    else ok "Temperatures fine (hottest sensor ${maxt}°C)"; fi
  fi
}

# ── 3. memory ────────────────────────────────────────────────────────
check_memory() {
  section "Memory"
  local mt ma st sf
  read -r mt ma st sf < <(awk '/^MemTotal/{t=$2} /^MemAvailable/{a=$2} /^SwapTotal/{s=$2} /^SwapFree/{f=$2}
                               END{print t+0, a+0, s+0, f+0}' /proc/meminfo)
  local pct=$(( ma * 100 / mt ))
  info "RAM: $(gib "$mt") GiB total, $(gib "$ma") GiB available (${pct}%)"
  if   (( pct < 10 )); then crit "RAM almost full" "Close heavy apps/tabs; check 'top memory users' below."
  elif (( pct < 20 )); then warn "RAM is getting tight" "Close unused apps/tabs; check 'top memory users' below."
  else ok "Plenty of free RAM"; fi

  if (( st > 0 )); then
    local used=$(( st - sf )) kind="disk swap"
    swapon --show=NAME --noheadings 2>/dev/null | grep -q zram && kind="zram (compressed RAM)"
    info "Swap: $(gib "$used") of $(gib "$st") GiB used, type: $kind"
  fi
  local si so
  si=$(awk '{print $7}' <<< "$VMSTAT"); so=$(awk '{print $8}' <<< "$VMSTAT")
  if [[ -n $si ]]; then
    if   (( si + so > 500 )); then crit "System is actively swapping (${si}/${so} KiB/s in/out)" "Not enough RAM for current workload; close apps/tabs."
    elif (( si + so > 50 ));  then warn "Some swapping activity (${si}/${so} KiB/s in/out)" ""
    else ok "No swapping activity"; fi
  fi

  info "Top memory users:"
  ps -eo rss=,comm= --sort=-rss | head -5 |
    awk -v d="$DIM" -v n="$N" '{printf "      %s%7.0f MiB%s  %s\n", d, $1/1024, n, $2}'
}

# ── 4. disk ──────────────────────────────────────────────────────────
check_disk() {
  section "Disk"
  local tgt use avail
  while read -r tgt use avail; do
    use=${use%\%}
    info "$tgt: ${use}% used, $avail free"
    if   (( use >= 95 )); then crit "$tgt is almost full" "Free up space on $tgt (btrfs gets very slow when nearly full): clear ~/.cache, old flatpaks (flatpak uninstall --unused), dnf caches."
    elif (( use >= 85 )); then warn "$tgt is getting full" "Free some space on $tgt; btrfs (Nobara's default) slows down when full."
    fi
  done < <(df --output=target,pcent,avail -h / "$HOME" 2>/dev/null | tail -n +2 | sort -u)

  local src rota
  src=$(findmnt -n -o SOURCE / 2>/dev/null | sed 's/\[.*//')
  rota=$(lsblk -s -r -n -o TYPE,ROTA "$src" 2>/dev/null | awk '$1=="disk"{print $2; exit}')
  if   [[ $rota == 1 ]]; then warn "System is installed on a spinning hard drive (HDD)" "An SSD is the single biggest speed upgrade for an HDD system."
  elif [[ $rota == 0 ]]; then ok "System is on an SSD/NVMe"; fi

  local wa; wa=$(awk '{print $16}' <<< "$VMSTAT")
  if [[ -n $wa ]]; then
    if   (( wa > 20 )); then crit "Disk I/O wait is high (${wa}%), programs are waiting on the disk" "Find disk-heavy processes (sudo iotop); check background updates/indexing."
    elif (( wa > 8 ));  then warn "Disk I/O wait is elevated (${wa}%)" ""
    else ok "Disk I/O wait is low (${wa}%)"; fi
  fi

  local derr; derr=$(journalctl -k -b -p err -q --no-pager 2>/dev/null | grep -ciE 'I/O error|nvme.*(timeout|reset)|ata[0-9.]+: .*(failed|error)')
  (( derr > 0 )) && crit "Kernel log shows $derr disk error line(s) since boot" "Check drive health: sudo smartctl -a /dev/<disk>  (back up your data!)"
}

# ── 5. network ───────────────────────────────────────────────────────
pingtest() {
  ping -c 6 -i 0.25 -W 2 -q "$1" 2>/dev/null | awk '
    /packet loss/ {for(i=1;i<=NF;i++) if ($i ~ /%$/) l=$i}
    /^rtt|^round-trip/ {split($4,a,"/"); avg=a[2]; jit=a[4]}
    END {printf "%s %s %s\n", (l==""?"100%":l), (avg==""?"-":avg), (jit==""?"-":jit)}'
}

check_network() {
  section "Network   (fast.com = bandwidth; page loads depend on latency & DNS)"
  local gw iface
  read -r gw iface < <(ip route show default 2>/dev/null |
       awk '{for(i=1;i<=NF;i++){if($i=="via")g=$(i+1); if($i=="dev")d=$(i+1)} print g, d; exit}')
  if [[ -z $iface ]]; then crit "No default route (not connected?)" ""; return; fi
  info "Interface: $iface   Gateway: ${gw:-?}"

  if [[ -d /sys/class/net/$iface/wireless ]]; then
    local line sig rate chan ssid
    line=$(nmcli -t -f IN-USE,SIGNAL,RATE,CHAN,SSID dev wifi list --rescan no 2>/dev/null | awk -F: '$1=="*"{print; exit}')
    IFS=: read -r _ sig rate chan ssid <<< "$line"
    info "Wi-Fi '${ssid:-?}': signal ${sig:-?}%, rate ${rate:-?}, channel ${chan:-?}"
    if [[ $sig =~ ^[0-9]+$ ]]; then
      if   (( sig < 40 )); then crit "Weak Wi-Fi signal (${sig}%)" "Move closer to the router, use 5 GHz, or use ethernet. Weak signal = retries = laggy page loads even with good speedtests."
      elif (( sig < 60 )); then warn "Mediocre Wi-Fi signal (${sig}%)" "Better Wi-Fi placement/5 GHz/ethernet will reduce latency spikes."
      else ok "Wi-Fi signal is good"; fi
    fi
  else
    local sp; sp=$(cat "/sys/class/net/$iface/speed" 2>/dev/null)
    info "Wired link speed: ${sp:-?} Mb/s"
    [[ $sp == 10 || $sp == 100 ]] && warn "Ethernet negotiated at only $sp Mb/s" "Replace the cable or try another port; it should be 1000 Mb/s."
  fi

  note "Measuring latency…"
  local loss avg jit
  if [[ -n $gw ]]; then
    read -r loss avg jit < <(pingtest "$gw")
    if [[ $loss == 100% ]]; then
      info "Router doesn't answer ping (normal for some routers)"
    else
      info "Router:   ${avg} ms avg, jitter ${jit} ms, loss ${loss}"
      fgt "$avg" 20 && warn "High latency to your own router (${avg} ms)" "Local network problem (Wi-Fi interference/weak signal). Try ethernet or another Wi-Fi channel."
      fgt "${loss%\%}" 0 && warn "Packet loss to your router (${loss})" "Packet loss on the LAN makes pages stall; check Wi-Fi/cable."
    fi
  fi
  read -r loss avg jit < <(pingtest 1.1.1.1)
  if [[ $loss == 100% ]]; then
    warn "Can't ping 1.1.1.1 (blocked or offline)" ""
  else
    info "Internet: ${avg} ms avg, jitter ${jit} ms, loss ${loss}  (1.1.1.1)"
    if   fgt "${loss%\%}" 2; then crit "Packet loss to the internet (${loss})" "Packet loss causes stalls/half-loaded pages; reboot router, contact ISP if it persists."
    elif fgt "$avg" 80;      then warn "High internet latency (${avg} ms)" "Reboot router; check for bufferbloat (waveform.com/tools/bufferbloat)."
    else ok "Internet latency is good"; fi
  fi

  # DNS
  if have resolvectl; then
    local dns; dns=$(resolvectl dns 2>/dev/null | awk -F': ' 'NF>1 && $2!=""{print $2}' | tr '\n' ' ')
    info "DNS servers: ${dns:-unknown}"
  fi
  note "Testing DNS lookups…"
  local d s e t sum=0 n=0 fails=0 slow=""
  for d in wikipedia.org github.com reddit.com bbc.co.uk stackoverflow.com archlinux.org; do
    s=$(date +%s%N)
    if timeout 6 getent ahosts "$d" >/dev/null 2>&1; then
      e=$(date +%s%N); t=$(( (e - s) / 1000000 ))
      sum=$((sum + t)); ((n++))
      (( t > 300 )) && slow+="$d(${t}ms) "
    else
      ((fails++))
    fi
  done
  local avgdns=$(( n > 0 ? sum / n : 0 ))
  info "DNS: average lookup ${avgdns} ms, $fails failed ${slow:+, slow: $slow}"
  local dnsfix="Use a faster DNS: in NetworkManager set DNS to 1.1.1.1 / 9.9.9.9 (IPv4 → Automatic (addresses only)), or enable DNS-over-HTTPS in Firefox (Settings → Privacy → DNS over HTTPS)."
  if   (( fails > 0 ));     then crit "$fails DNS lookup(s) failed or timed out" "$dnsfix"
  elif (( avgdns > 500 ));  then crit "DNS is very slow (${avgdns} ms); every new site waits for this" "$dnsfix"
  elif (( avgdns > 150 ));  then warn "DNS is slowish (${avgdns} ms)" "$dnsfix"
  else ok "DNS is fast"; fi

  # IPv6
  if have curl; then
    if ip -6 addr show scope global 2>/dev/null | grep -q inet6; then
      if curl -6 -s -o /dev/null --max-time 5 https://ipv6.google.com; then
        ok "IPv6 works"
      else
        crit "You have an IPv6 address but IPv6 internet is broken" \
             "Broken IPv6 makes Firefox try IPv6 first and stall. Fix IPv6 on the router, or set network.dns.disableIPv6 = true in about:config (or IPv6 → Disabled in NetworkManager)."
      fi
    else
      info "IPv4 only (no global IPv6 address), fine"
    fi

    # HTTP timings
    note "Timing real page requests…"
    printf '    %s%-20s %7s %7s %7s %9s %8s%s\n' "$DIM" "site" "dns" "connect" "tls" "1st byte" "total" "$N"
    local u a b c fb tot code hfail=0 slowsites=""
    for u in https://www.google.com https://www.wikipedia.org https://www.youtube.com https://github.com https://www.reddit.com; do
      read -r a b c fb tot code < <(curl -o /dev/null -s --max-time 15 \
           -w '%{time_namelookup} %{time_connect} %{time_appconnect} %{time_starttransfer} %{time_total} %{http_code}\n' "$u")
      if [[ -z $code || $code == 000 ]]; then
        printf '    %-20s %sfailed / timed out%s\n' "${u#https://}" "$R" "$N"; ((hfail++)); continue
      fi
      printf '    %-20s %5sms %5sms %5sms %7sms %6sms\n' "${u#https://}" "$(ms "$a")" "$(ms "$b")" "$(ms "$c")" "$(ms "$fb")" "$(ms "$tot")"
      fgt "$fb" 1.5 && slowsites+="${u#https://} "
    done
    (( hfail > 0 ))   && crit "$hfail test site(s) failed to load" "Check firewall/VPN/proxy settings; failures here point to network, not Firefox."
    [[ -n $slowsites ]] && warn "Slow responses from: $slowsites" "Slow 'connect'/'tls' columns = network/route; slow 'dns' = DNS; all fast here but Firefox slow = browser-side."
    (( hfail == 0 )) && [[ -z $slowsites ]] && ok "Pages respond quickly from the command line"
  fi

  [[ -n ${http_proxy}${https_proxy}${HTTP_PROXY}${HTTPS_PROXY} ]] && \
    warn "A proxy is set in your environment" "Proxies add latency; unset http(s)_proxy if you don't need it."
}

# ── 6. Firefox ───────────────────────────────────────────────────────
check_firefox() {
  section "Firefox"
  local kinds=""
  have firefox && kinds+="rpm "
  have flatpak && flatpak info org.mozilla.firefox >/dev/null 2>&1 && kinds+="flatpak "
  if [[ -z $kinds ]]; then info "Firefox not found"; return; fi
  info "Installed as: $kinds"
  have firefox && info "Version: $(firefox --version 2>/dev/null)"
  [[ $kinds == "rpm flatpak " ]] && warn "Firefox is installed twice (rpm + flatpak)" "Pick one Firefox and remove the other; two copies = two profiles and confusion about which one is slow."

  local ffn ffmem
  read -r ffn ffmem < <(ps -eo rss=,args= | awk '/[f]irefox/{n++; s+=$1} END{printf "%d %d\n", n, s/1024}')
  if (( ffn > 0 )); then
    info "Running: $ffn processes using ~${ffmem} MiB RAM"
    (( ffmem > 6000 )) && warn "Firefox uses a lot of RAM (${ffmem} MiB)" "Close unused tabs; use about:processes to find heavy tabs and about:unloads to unload them."
  else
    note "Firefox isn't running; start it before the script to measure its live usage."
  fi

  local newest="" base p
  for base in "$HOME/.mozilla/firefox" "$HOME/.config/mozilla/firefox" \
              "$HOME/.var/app/org.mozilla.firefox/.mozilla/firefox" \
              "$HOME/.var/app/org.mozilla.firefox/config/mozilla/firefox"; do
    for p in "$base"/*/prefs.js; do
      [[ -f $p ]] || continue
      [[ -z $newest || $p -nt $newest ]] && newest=$p
    done
  done
  if [[ -z $newest ]]; then info "No Firefox profile found"; return; fi
  local prof=${newest%/prefs.js}
  info "Active profile: ${prof/#$HOME/\~}  ($(du -sh "$prof" 2>/dev/null | cut -f1))"

  pref() { grep -oP "^user_pref\(\"\Q$1\E\",\s*\K[^)]+" "$newest" 2>/dev/null | tail -1 | tr -d '" '; }

  local sess; sess=$(stat -c %s "$prof/sessionstore-backups/recovery.jsonlz4" 2>/dev/null)
  if [[ -n $sess ]] && (( sess > 20*1024*1024 )); then
    warn "Huge session file ($((sess/1024/1024)) MiB), lots of tabs/history" "Close or bookmark old tabs; Firefox rewrites this file every 15 s, which costs disk I/O."
  fi

  local ext; ext=$(ls "$prof/extensions" 2>/dev/null | grep -c '\.xpi$')
  info "Extensions installed: $ext"
  (( ext > 15 )) && warn "Many extensions ($ext)" "Disable extensions you don't need; test in Troubleshoot Mode to see if they're the cause."

  [[ -f $prof/user.js ]] && info "Custom user.js present (hardening configs like arkenfox can slow page loads)"

  [[ $(pref layers.acceleration.disabled) == true ]] && \
    warn "Hardware acceleration is disabled in Firefox" "Settings → General → Performance: enable hardware acceleration (or reset layers.acceleration.disabled in about:config)."
  [[ $(pref gfx.webrender.software) == true ]] && \
    warn "Firefox is forced to software rendering" "Reset gfx.webrender.software to default in about:config."

  case $(pref network.proxy.type) in
    4) warn "Firefox proxy is set to 'Auto-detect' (WPAD)" "Settings → Network Settings → choose 'No proxy' or 'Use system proxy'. Auto-detect can add seconds to each new connection." ;;
    2) info "Firefox uses a PAC proxy script" ;;
    1) info "Firefox uses a manual proxy" ;;
  esac

  case $(pref network.trr.mode) in
    2) info "DNS-over-HTTPS: on (with fallback)" ;;
    3) info "DNS-over-HTTPS: strict (DoH only); if the DoH provider is slow, every new site is slow" ;;
    5) info "DNS-over-HTTPS: explicitly off" ;;
  esac
  [[ $(pref network.dns.disableIPv6) == true ]]   && info "IPv6 disabled inside Firefox"
  [[ $(pref network.dns.disablePrefetch) == true || $(pref network.prefetch-next) == false ]] && \
    warn "DNS/link prefetching is disabled" "Reset network.dns.disablePrefetch and network.prefetch-next in about:config; prefetching makes pages feel faster."
  [[ $(pref browser.cache.disk.enable) == false ]] && \
    warn "Firefox disk cache is disabled" "Reset browser.cache.disk.enable in about:config; without cache everything re-downloads."

  local name cache c
  name=$(basename "$prof")
  for c in "$HOME/.cache/mozilla/firefox/$name" "$HOME/.var/app/org.mozilla.firefox/cache/mozilla/firefox/$name"; do
    [[ -d $c ]] && cache=$(du -sh "$c" 2>/dev/null | cut -f1)
  done
  [[ -n $cache ]] && info "Cache size: $cache"

  RECS+=("Firefox quick test: Help → Troubleshoot Mode. If it's fast there, an extension/setting is the cause; about:support → 'Refresh Firefox' resets it while keeping bookmarks/passwords.")
}

# ── 7. graphics ──────────────────────────────────────────────────────
check_graphics() {
  section "Graphics"
  if have lspci; then
    local gpus l
    gpus=$(lspci -k 2>/dev/null | awk '
      /VGA compatible|3D controller|Display controller/ {dev=$0; sub(/^[^ ]+ [^:]+: /,"",dev)}
      /Kernel driver in use/ && dev {print dev " → driver: " $NF; dev=""}')
    while IFS= read -r l; do [[ -n $l ]] && info "$l"; done <<< "$gpus"
    if grep -qi nvidia <<< "$gpus" && grep -q 'driver: nouveau' <<< "$gpus"; then
      crit "NVIDIA GPU is running the slow open 'nouveau' driver" "Install the proprietary NVIDIA driver with Nobara's Driver Manager app, then reboot."
    fi
  fi
  if have glxinfo; then
    local rend; rend=$(glxinfo -B 2>/dev/null | awk -F': ' '/renderer string/{print $2}')
    if [[ -n $rend ]]; then
      info "OpenGL renderer: $rend"
      [[ $rend == *llvmpipe* ]] && crit "Desktop is using SOFTWARE rendering (llvmpipe)" "GPU driver isn't working. Run Nobara's Driver Manager/updater and reboot."
    fi
  fi
}

# ── 8. background & health ───────────────────────────────────────────
check_services() {
  section "Background activity & system health"
  local comms busy="" pn
  comms=$(ps -eo comm=)
  for pn in baloo_file_extractor baloo_file tracker-miner-fs-3 packagekitd dnf dnf5 rpm flatpak akmods btrfs updatedb; do
    grep -qxF "${pn:0:15}" <<< "$comms" && busy+="$pn "
  done
  if [[ -n $busy ]]; then
    warn "Background jobs running: $busy" "Let updates finish. If baloo (KDE file indexer) keeps running: balooctl6 suspend  (or balooctl6 disable)."
  else
    ok "No heavy background jobs (updates/indexers) running"
  fi

  local failed
  failed=$( { systemctl --failed --no-legend --plain; systemctl --user --failed --no-legend --plain; } 2>/dev/null | awk '{print $1}' | tr '\n' ' ')
  if [[ -n ${failed// /} ]]; then
    warn "Failed services: $failed" "Inspect with: systemctl --failed   and   journalctl -b -u <service>"
  else
    ok "No failed services"
  fi

  local errs; errs=$(journalctl -b -p err -q --no-pager 2>/dev/null | wc -l)
  if (( errs > 300 )); then
    warn "$errs error lines in the system log since boot" "Run: journalctl -b -p err | less  (repeating GPU/Wi-Fi/disk errors often explain slowness)."
  else
    info "$errs error lines in the system log since boot"
  fi
}

# ── verdict ──────────────────────────────────────────────────────────
summary() {
  section "Verdict"
  (( SCORE < 0 )) && SCORE=0
  local col=$G label="Healthy" i bar="" filled=$(( SCORE / 5 ))
  (( SCORE < 85 )) && col=$Y label="Some issues found"
  (( SCORE < 60 )) && col=$R label="Needs attention"
  for ((i=0; i<20; i++)); do (( i < filled )) && bar+="█" || bar+="░"; done
  printf '\n  %sHealth score: %3d/100  %s  %s%s\n' "$BOLD$col" "$SCORE" "$bar" "$label" "$N"
  printf '  %s%d critical, %d warnings%s\n' "$DIM" "$CRITS" "$WARNS" "$N"

  if (( ${#RECS[@]} > 0 )); then
    printf '\n  %sWhat to do (most important first):%s\n' "$BOLD" "$N"
    local -A seen; local r n=0
    for r in "${RECS[@]}"; do
      [[ -n ${seen[$r]} ]] && continue; seen[$r]=1
      printf '  %s%2d.%s %s\n' "$col" $((++n)) "$N" "$r"
    done
  fi
  printf '\n  %sNote: fast.com measures bandwidth. Slow page *loading* is usually latency,\n' "$DIM"
  printf '  DNS, broken IPv6, or the browser itself; those are what this script checks.%s\n' "$N"
}

main() {
  banner
  VMSTAT=$(vmstat 1 3 2>/dev/null | tail -1)
  check_system
  check_cpu
  check_memory
  check_disk
  check_network
  check_firefox
  check_graphics
  check_services
  summary
}

main 2>&1 | tee "$LOG.tmp"
sed -r 's/\x1b\[[0-9;]*m//g' "$LOG.tmp" > "$LOG" && rm -f "$LOG.tmp"
printf '\n  %sReport saved to %s%s\n\n' "$DIM" "$LOG" "$N"
