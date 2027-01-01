# One machine's vital signs, a line of JSON every 2 seconds, until nobody
# reads them. tailtop.sh runs it here, and sends it to the other hosts over
# ssh (`bash -s HOST`), so a host needn't have this version of it, or any:
# only what every NixOS host here has (top, gawk, df).
#
#   {host, online, cpu, cpu_fill, cpu_empty, cores, mem..., mem_text, gpu,
#    gpu_text, disk, disk_text, net_text, temp, load, up, fans, fans_text,
#    procs}
#
# cores is a bar per core, net_text the download and upload rates, and procs
# the busiest processes as a text table. fans is "max" or "auto" where
# fan-control runs the fans (hosts/pc and hosts/thinkpad), else empty.

export LC_ALL=C
# HOME: a toprc of yours would change the columns
HOME=/ XDG_CONFIG_HOME=/ top -b -d 2 -w 200 2>/dev/null | gawk -v host="${1:?}" -v rows=12 -v width=24 '
  function slurp(file,  line) {
    line = ""
    if ((getline line < file) < 0) line = ""
    close(file)
    return line
  }
  function run(cmd,  line) {
    line = ""
    cmd | getline line
    close(cmd)
    return line
  }
  function json(s) {
    gsub(/[[:cntrl:]]/, "", s)
    gsub(/\\/, "\\\\", s)
    gsub(/"/, "\\\"", s)
    return "\"" s "\""
  }
  function repeat(s, n,  out) {
    out = ""
    while (n-- > 0) out = out s
    return out
  }
  function meter(name, pct,  n) {
    n = int(pct * width / 100 + 0.5)
    if (n > width) n = width
    return sprintf("\"%s\":%d,\"%s_fill\":\"%s\",\"%s_empty\":\"%s\"",
      name, pct + 0.5, name, repeat("━", n), name, repeat("─", width - n))
  }
  # top gives large sizes as "979.6m" or "12.5g", the rest in KiB
  function size(kib) {
    if (kib ~ /m$/) kib = (kib + 0) * 1024
    else if (kib ~ /g$/) kib = (kib + 0) * 1048576
    else if (kib ~ /t$/) kib = (kib + 0) * 1073741824
    else kib += 0
    if (kib >= 1048576) return gib(kib) "G"
    if (kib >= 1024) return int(kib / 1024) "M"
    return kib "K"
  }
  function gib(kib) { return sprintf("%.1f", kib / 1048576) }

  # busy share of each CPU since the last call; the bars go to `cores`
  function sample_cpu(  line, f, i, idle, total, share, all) {
    cores = ""
    all = 0
    while ((getline line < "/proc/stat") > 0) {
      if (line !~ /^cpu/) break
      split(line, f, " ")
      total = 0
      for (i = 2; i <= 9; i++) total += f[i]
      idle = f[5] + f[6]
      share = 0
      if (total > total0[f[1]]) share = 1 - (idle - idle0[f[1]]) / (total - total0[f[1]])
      if (share < 0) share = 0
      total0[f[1]] = total
      idle0[f[1]] = idle
      if (f[1] == "cpu") all = share * 100
      else cores = cores bar[int(share * 7 + 0.5)]
    }
    close("/proc/stat")
    return all
  }

  function sample_mem(  line, f, m) {
    while ((getline line < "/proc/meminfo") > 0) {
      split(line, f, /[: ]+/)
      m[f[1]] = f[2]
    }
    close("/proc/meminfo")
    mem = (m["MemTotal"] - m["MemAvailable"]) * 100 / m["MemTotal"]
    mem_text = gib(m["MemTotal"] - m["MemAvailable"]) "/" gib(m["MemTotal"]) "G"
    swap = m["SwapTotal"] - m["SwapFree"]
    if (swap > 104858) mem_text = mem_text " +" gib(swap) "G swap"
  }

  function sample_gpu(  f, busy) {
    gpu = -1
    gpu_text = ""
    if (nvidia) {
      split(run("timeout 1 nvidia-smi --query-gpu=utilization.gpu,memory.used,memory.total --format=csv,noheader,nounits 2>/dev/null"), f, /, */)
      if (f[1] ~ /^[0-9]+$/) {
        gpu = f[1]
        gpu_text = sprintf("%.1f/%.1fG", f[2] / 1024, f[3] / 1024)
      }
    } else if (gpu_file != "") {
      busy = slurp(gpu_file)
      if (busy ~ /^[0-9]+$/) gpu = busy
    }
  }

  function rate(bytes) {
    if (bytes >= 1e9) return sprintf("%.1f GB/s", bytes / 1e9)
    if (bytes >= 1e6) return sprintf("%.1f MB/s", bytes / 1e6)
    if (bytes >= 1e3) return sprintf("%d kB/s", bytes / 1e3)
    return sprintf("%d B/s", bytes)
  }

  # Traffic since the last call, over the real network cards only: they carry
  # what goes through Tailscale, bridges and containers too, so counting those
  # as well would count it twice.
  function sample_net(  line, f, now, down, up, secs) {
    down = up = 0
    while ((getline line < "/proc/net/dev") > 0) {
      sub(/^ +/, "", line)
      split(line, f, /[: ]+/)
      if (!index(cards, " " f[1] "/device ")) continue
      # a card that was just plugged in, or reset, has nothing to compare with
      if (f[1] in down0 && f[2] >= down0[f[1]] && f[10] >= up0[f[1]]) {
        down += f[2] - down0[f[1]]
        up += f[10] - up0[f[1]]
      }
      down0[f[1]] = f[2]
      up0[f[1]] = f[10]
    }
    close("/proc/net/dev")
    now = slurp("/proc/uptime") + 0
    secs = now - net_time
    net_time = now
    if (secs <= 0) secs = 1
    net_text = sprintf("↓ %-10s ↑ %s", rate(down / secs), rate(up / secs))
  }

  function sample_fans(  file, x, pct, rpm) {
    fans = fans_text = ""
    if (!has_fans) return
    file = "/run/fan-control/request/max"
    fans = (getline x < file) < 0 ? "auto" : "max"
    close(file)
    pct = slurp("/run/fan-control/percent")
    rpm = slurp("/run/fan-control/rpm")
    fans_text = pct != "" ? pct "%" : rpm != "" ? rpm " rpm" : "not running"
  }

  function find_cards() { cards = " " run("cd /sys/class/net && echo */device") " " }

  function uptime(s) {
    if (s >= 86400) return sprintf("%dd %dh", s / 86400, s % 86400 / 3600)
    if (s >= 3600) return sprintf("%dh %dm", s / 3600, s % 3600 / 60)
    return sprintf("%dm", s / 60)
  }

  function emit(  f, cpu, out) {
    cpu = sample_cpu()
    sample_mem()
    sample_gpu()
    if (rounds++ % 15 == 0) {
      split(run("df -Ph / | tail -n1"), disk, " ")
      find_cards()
    }
    sample_net()
    sample_fans()
    split(slurp("/proc/loadavg"), f, " ")
    out = "{\"host\":" json(host) ",\"online\":true," meter("cpu", cpu) "," meter("mem", mem) "," \
      meter("disk", disk[5] + 0) "," meter("gpu", gpu < 0 ? 0 : gpu) ",\"has_gpu\":" (gpu < 0 ? "false" : "true")
    out = out ",\"cores\":" json(cores) ",\"mem_text\":" json(mem_text) ",\"gpu_text\":" json(gpu_text) \
      ",\"disk_text\":" json(disk[4] " free") ",\"net_text\":" json(net_text) ",\"load\":" json(f[1] " " f[2] " " f[3]) \
      ",\"fans\":" json(fans) ",\"fans_text\":" json(fans_text)
    out = out ",\"temp\":" json(temp_file == "" ? "" : sprintf("%d°C", slurp(temp_file) / 1000)) \
      ",\"up\":" json(uptime(slurp("/proc/uptime") + 0)) ",\"procs\":\"" table "\"}"
    print out
    fflush()
  }

  BEGIN {
    split("▂ ▃ ▄ ▅ ▆ ▇ █", b, " ")
    bar[0] = "▁"
    for (i in b) bar[i] = b[i]
    has_fans = run("test -d /run/fan-control/request && echo yes") != ""
    nvidia = run("command -v nvidia-smi") != ""
    gpu_file = run("ls /sys/class/drm/card*/device/gpu_busy_percent 2>/dev/null")
    temp_file = run("grep -lxE \"k10temp|coretemp\" /sys/class/hwmon/hwmon*/name 2>/dev/null")
    if (temp_file != "") sub(/name$/, "temp1_input", temp_file)
    sample_cpu()
    find_cards()
    sample_net()
  }

  /^top - / { n = -1; table = ""; next }
  $1 == "PID" { n = 0; next }
  n >= 0 && NF >= 12 {
    # top itself is the busiest thing on an idle machine; leave it out
    if ($12 == "top") next
    name = $12
    for (i = 13; i <= NF; i++) name = name " " $i
    # ".name-wrapped" is how nixpkgs wraps a program, cut off at 15 letters
    if (sub(/^\./, "", name)) sub(/-w(r(a(p(p(ed?)?)?)?)?)?$/, "", name)
    row = json(sprintf("%5s %5s %6s  %-8.8s %-15.15s", $9, $10, size($6), $2, name))
    table = table (n ? "\\n" : "") substr(row, 2, length(row) - 2)
    if (++n == rows) { emit(); n = -1 }
  }
'
