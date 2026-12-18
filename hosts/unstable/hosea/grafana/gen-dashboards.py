#!/usr/bin/env python3
"""Generates the Grafana dashboards provisioned on hosea.

    python3 hosts/unstable/hosea/grafana/gen-dashboards.py

Writes one JSON file per dashboard into ./dashboards/<folder>/. hosea's
default.nix provisions that directory with foldersFromFilesStructure.
"""
import json, pathlib

OUT = pathlib.Path(__file__).parent / "dashboards"
DS = {"type": "prometheus", "uid": "prometheus"}


# --------------------------------------------------------------------------
# tiny dashboard DSL
# --------------------------------------------------------------------------
class Dash:
    def __init__(self, uid, title, tags=(), variables=(), refresh="1m", time_from="now-6h"):
        self.uid, self.title, self.tags = uid, title, list(tags)
        self.vars, self.refresh, self.time_from = list(variables), refresh, time_from
        self.panels, self.x, self.y, self.rowh, self.pid = [], 0, 0, 0, 1

    def _place(self, w, h):
        if self.x + w > 24:
            self.x, self.y, self.rowh = 0, self.y + self.rowh, 0
        pos = {"x": self.x, "y": self.y, "w": w, "h": h}
        self.x += w
        self.rowh = max(self.rowh, h)
        return pos

    def row(self, title, collapsed=False):
        if self.x:
            self.x, self.y, self.rowh = 0, self.y + self.rowh, 0
        self.panels.append({"id": self.pid, "type": "row", "title": title, "collapsed": collapsed,
                            "gridPos": {"x": 0, "y": self.y, "w": 24, "h": 1}, "panels": []})
        self.pid += 1
        self.y += 1
        return self

    def add(self, ptype, title, targets, w=12, h=8, unit=None, thresholds=None, decimals=None,
            min=None, max=None, opts=None, field_overrides=None, desc=None, transformations=None, mappings=None):
        if isinstance(targets, str):
            targets = [(targets, "")]
        tgts = []
        for i, t in enumerate(targets):
            expr, legend, *rest = t if isinstance(t, tuple) else (t, "")
            tg = {"datasource": DS, "expr": expr, "legendFormat": legend, "refId": chr(65 + i)}
            if rest and rest[0] == "table":
                tg.update({"format": "table", "instant": True, "legendFormat": ""})
            elif ptype in ("stat", "gauge", "bargauge"):
                tg["instant"] = True
            tgts.append(tg)
        defaults = {}
        if unit: defaults["unit"] = unit
        if decimals is not None: defaults["decimals"] = decimals
        if min is not None: defaults["min"] = min
        if max is not None: defaults["max"] = max
        if mappings: defaults["mappings"] = mappings
        if thresholds:
            defaults["thresholds"] = {"mode": "absolute", "steps": [{"color": "green", "value": None}] + [
                {"color": c, "value": v} for v, c in thresholds]}
            defaults["color"] = {"mode": "thresholds"}
        if ptype == "timeseries":
            defaults.setdefault("custom", {}).update({"lineWidth": 1, "fillOpacity": 10, "showPoints": "never",
                                                      **({"thresholdsStyle": {"mode": "dashed"}} if thresholds else {})})
            if thresholds:
                defaults["color"] = {"mode": "palette-classic"}
        p = {"id": self.pid, "type": ptype, "title": title, "datasource": DS,
             "gridPos": self._place(w, h), "targets": tgts,
             "fieldConfig": {"defaults": defaults, "overrides": field_overrides or []},
             "options": opts or {}}
        if desc: p["description"] = desc
        if transformations: p["transformations"] = transformations
        if ptype == "timeseries":
            p["options"] = {"legend": {"displayMode": "list", "placement": "bottom"},
                            "tooltip": {"mode": "multi", "sort": "desc"}, **(opts or {})}
        if ptype == "stat":
            p["options"] = {"reduceOptions": {"calcs": ["lastNotNull"]}, "colorMode": "background",
                            "graphMode": "none", "textMode": "auto", **(opts or {})}
        self.panels.append(p)
        self.pid += 1
        return self

    # shorthands
    def ts(self, title, targets, **kw): return self.add("timeseries", title, targets, **kw)
    def stat(self, title, targets, w=4, h=4, **kw): return self.add("stat", title, targets, w=w, h=h, **kw)
    def gauge(self, title, targets, w=6, h=6, **kw): return self.add("gauge", title, targets, w=w, h=h, **kw)
    def bars(self, title, targets, w=12, h=8, **kw):
        kw.setdefault("opts", {"displayMode": "gradient", "orientation": "horizontal", "showUnfilled": True,
                               "reduceOptions": {"calcs": ["lastNotNull"]}})
        return self.add("bargauge", title, targets, w=w, h=h, **kw)
    def table(self, title, expr, w=24, h=8, organize=None, **kw):
        tr = [{"id": "merge"}, {"id": "organize", "options": organize or {"excludeByName": {"Time": True}}}]
        return self.add("table", title, [(e, "", "table") for e in ([expr] if isinstance(expr, str) else expr)],
                        w=w, h=h, transformations=tr, opts={"showHeader": True, "cellHeight": "sm"}, **kw)

    def write(self, folder):
        templating = []
        for v in self.vars:
            name, query, *rest = v
            multi = rest[0] if rest else True
            templating.append({"name": name, "type": "query", "datasource": DS, "query": {"query": query, "refId": "v"},
                               "definition": query, "refresh": 2, "includeAll": multi, "multi": multi, "sort": 1,
                               "current": {"selected": True, "text": ["All"], "value": ["$__all"]} if multi else {}})
        d = {"uid": self.uid, "title": self.title, "tags": self.tags, "schemaVersion": 39, "version": 1,
             "editable": True, "graphTooltip": 1, "refresh": self.refresh,
             "time": {"from": self.time_from, "to": "now"}, "timezone": "browser",
             "templating": {"list": templating}, "panels": self.panels,
             "links": [{"title": "Homelab", "type": "dashboards", "tags": ["homelab"], "asDropdown": True}]}
        p = OUT / folder / f"{self.uid}.json"
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(json.dumps(d, indent=1) + "\n")
        return p


PCT = [(0.80, "orange"), (0.90, "red")]
PCT100 = [(80, "orange"), (90, "red")]
UP = [{"type": "value", "options": {"0": {"text": "DOWN", "color": "red"}, "1": {"text": "UP", "color": "green"}}}]
FS = 'fstype!~"tmpfs|ramfs|overlay|squashfs|nsfs|fuse.*",mountpoint!~"/nix/store|/run.*|/var/lib/kubelet.*|/var/lib/rancher.*"'
dashboards = []

# ==========================================================================
# 1. Homelab overview -- every server at a glance, danger zones in colour
# ==========================================================================
d = Dash("homelab-overview", "Homelab Overview", tags=["homelab", "overview"], refresh="30s", time_from="now-3h")
d.row("Health")
d.stat("Hosts up", 'count(up{job="node"} == 1)', thresholds=[(0, "green")])
d.stat("Hosts DOWN", 'count(up{job="node"} == 0) or vector(0)', thresholds=[(1, "red")])
d.stat("Firing alerts (warning+)", 'count(ALERTS{alertstate="firing",severity=~"warning|critical"}) or vector(0)',
       thresholds=[(1, "orange"), (3, "red")])
d.stat("Critical alerts", 'count(ALERTS{alertstate="firing",severity="critical"}) or vector(0)', thresholds=[(1, "red")])
d.stat("Appliances unreachable", 'count(probe_success{job="icmp"} == 0) or vector(0)', thresholds=[(1, "red")])
d.stat("Failed systemd units", 'count(systemd_unit_state{state="failed"} == 1) or vector(0)', thresholds=[(1, "orange")])
d.table("Active alerts", 'ALERTS{alertstate="firing",severity!="none"}', h=6,
        organize={"excludeByName": {"Time": True, "Value": True, "__name__": True, "alertstate": True}})

d.row("Servers (NixOS) — red = danger territory")
d.table("All servers", [
    'up{job="node"}',
    'instance:cpu_utilisation:ratio',
    'instance:memory_utilisation:ratio',
    f'max by (instance) (1 - node_filesystem_avail_bytes{{{FS}}} / node_filesystem_size_bytes{{{FS}}})',
    'instance:load_per_core:ratio',
    'max by (instance) (rate(node_disk_io_time_seconds_total{device!~"dm-.*|loop.*|sr.*"}[5m]))',
    'time() - node_boot_time_seconds',
    'max by (instance) (node_hwmon_temp_celsius)',
], h=11, organize={
    "excludeByName": {"Time": True, "job": True, "__name__": True},
    "renameByName": {"Value #A": "Up", "Value #B": "CPU", "Value #C": "Memory", "Value #D": "Fullest disk",
                     "Value #E": "Load/core", "Value #F": "Disk busy", "Value #G": "Uptime", "Value #H": "Max temp"}},
    field_overrides=[
        {"matcher": {"id": "byName", "options": "Up"},
         "properties": [{"id": "mappings", "value": UP}, {"id": "custom.cellOptions", "value": {"type": "color-background"}}]},
        *[{"matcher": {"id": "byName", "options": n},
           "properties": [{"id": "unit", "value": "percentunit"}, {"id": "max", "value": 1},
                          {"id": "custom.cellOptions", "value": {"type": "gauge", "mode": "lcd"}},
                          {"id": "thresholds", "value": {"mode": "absolute", "steps": [
                              {"color": "green", "value": None}, {"color": "orange", "value": 0.8}, {"color": "red", "value": 0.9}]}}]}
          for n in ("CPU", "Memory", "Fullest disk", "Disk busy")],
        {"matcher": {"id": "byName", "options": "Load/core"},
         "properties": [{"id": "decimals", "value": 2}, {"id": "custom.cellOptions", "value": {"type": "color-text"}},
                        {"id": "thresholds", "value": {"mode": "absolute", "steps": [
                            {"color": "green", "value": None}, {"color": "orange", "value": 1}, {"color": "red", "value": 2}]}}]},
        {"matcher": {"id": "byName", "options": "Uptime"}, "properties": [{"id": "unit", "value": "s"}]},
        {"matcher": {"id": "byName", "options": "Max temp"},
         "properties": [{"id": "unit", "value": "celsius"}, {"id": "custom.cellOptions", "value": {"type": "color-text"}},
                        {"id": "thresholds", "value": {"mode": "absolute", "steps": [
                            {"color": "green", "value": None}, {"color": "orange", "value": 75}, {"color": "red", "value": 90}]}}]},
    ])
d.ts("CPU utilisation", [("instance:cpu_utilisation:ratio", "{{instance}}")], w=12, unit="percentunit", max=1, thresholds=PCT)
d.ts("Memory utilisation", [("instance:memory_utilisation:ratio", "{{instance}}")], w=12, unit="percentunit", max=1, thresholds=PCT)
d.ts("Fullest filesystem per host",
     [(f'max by (instance) (1 - node_filesystem_avail_bytes{{{FS}}} / node_filesystem_size_bytes{{{FS}}})', "{{instance}}")],
     w=12, unit="percentunit", max=1, thresholds=PCT)
d.ts("Disk busy (max device)",
     [('max by (instance) (rate(node_disk_io_time_seconds_total{device!~"dm-.*|loop.*|sr.*"}[5m]))', "{{instance}}")],
     w=12, unit="percentunit", max=1, thresholds=PCT)
d.ts("Network in", [('sum by (instance) (rate(node_network_receive_bytes_total{device!~"lo|veth.*|cni.*|flannel.*|tailscale.*|nebula.*|vnet.*|br-.*|docker.*|podman.*"}[5m]))', "{{instance}}")], w=12, unit="Bps")
d.ts("Network out", [('sum by (instance) (rate(node_network_transmit_bytes_total{device!~"lo|veth.*|cni.*|flannel.*|tailscale.*|nebula.*|vnet.*|br-.*|docker.*|podman.*"}[5m]))', "{{instance}}")], w=12, unit="Bps")

d.row("Appliances")
d.table("Reachability", ['probe_success{job="icmp"}', 'probe_duration_seconds{job="icmp"}'], w=12, h=10,
        organize={"excludeByName": {"Time": True, "job": True, "__name__": True},
                  "renameByName": {"Value #A": "Ping", "Value #B": "RTT"}},
        field_overrides=[{"matcher": {"id": "byName", "options": "Ping"},
                          "properties": [{"id": "mappings", "value": UP},
                                         {"id": "custom.cellOptions", "value": {"type": "color-background"}}]},
                         {"matcher": {"id": "byName", "options": "RTT"}, "properties": [{"id": "unit", "value": "s"}]}])
d.table("Web endpoints", ['probe_success{job=~"http-.*"}', 'probe_http_status_code{job=~"http-.*"}', 'probe_duration_seconds{job=~"http-.*"}'],
        w=12, h=10, organize={"excludeByName": {"Time": True, "__name__": True},
                              "renameByName": {"Value #A": "Up", "Value #B": "HTTP", "Value #C": "Latency"}},
        field_overrides=[{"matcher": {"id": "byName", "options": "Up"},
                          "properties": [{"id": "mappings", "value": UP},
                                         {"id": "custom.cellOptions", "value": {"type": "color-background"}}]},
                         {"matcher": {"id": "byName", "options": "Latency"}, "properties": [{"id": "unit", "value": "s"}]}])
d.bars("TLS certificate days left", [('(probe_ssl_earliest_cert_expiry - time()) / 86400', "{{instance}}")],
       w=12, h=7, unit="d", decimals=0, thresholds=None,
       field_overrides=[{"matcher": {"id": "byFrameRefID", "options": "A"}, "properties": [
           {"id": "thresholds", "value": {"mode": "absolute", "steps": [
               {"color": "red", "value": None}, {"color": "orange", "value": 7}, {"color": "green", "value": 21}]}},
           {"id": "color", "value": {"mode": "thresholds"}}]}])
d.stat("Proxmox nodes up", 'count(pve_up{id=~"node/.*"} == 1)', w=4, h=7)
d.stat("Proxmox guests running", 'count(pve_up{id=~"(qemu|lxc)/.*"} == 1)', w=4, h=7)
d.stat("nas1 uptime", 'scale_nas1_system_uptime_uptime', w=4, h=7, unit="s")
dashboards.append((d, "Homelab"))

# ==========================================================================
# 2. Node detail -- per-host deep dive (CPU, mem, disk, IO, procs, net)
# ==========================================================================
d = Dash("node-detail", "Server Detail", tags=["homelab", "node"],
         variables=[("instance", 'label_values(node_uname_info, instance)', False)])
I = 'instance="$instance"'
d.row("Summary")
d.stat("Up", f'up{{job="node",{I}}}', mappings=UP, thresholds=[(1, "green")],
       field_overrides=[{"matcher": {"id": "byFrameRefID", "options": "A"}, "properties": [
           {"id": "thresholds", "value": {"mode": "absolute", "steps": [{"color": "red", "value": None}, {"color": "green", "value": 1}]}}]}])
d.stat("Uptime", f'time() - node_boot_time_seconds{{{I}}}', unit="s", opts={"colorMode": "none"})
d.stat("CPU cores", f'count(node_cpu_seconds_total{{mode="idle",{I}}})', opts={"colorMode": "none"})
d.stat("RAM", f'node_memory_MemTotal_bytes{{{I}}}', unit="bytes", opts={"colorMode": "none"})
d.stat("Kernel", [(f'node_uname_info{{{I}}}', "{{release}}")], opts={"colorMode": "none", "textMode": "name"})
d.stat("Running procs", f'node_procs_running{{{I}}}', opts={"colorMode": "none"})
d.gauge("CPU", f'instance:cpu_utilisation:ratio{{{I}}}', unit="percentunit", min=0, max=1, thresholds=PCT)
d.gauge("Memory", f'instance:memory_utilisation:ratio{{{I}}}', unit="percentunit", min=0, max=1, thresholds=PCT)
d.gauge("Swap", f'1 - node_memory_SwapFree_bytes{{{I}}} / node_memory_SwapTotal_bytes{{{I}}}', unit="percentunit", min=0, max=1, thresholds=PCT)
d.gauge("Root FS", f'1 - node_filesystem_avail_bytes{{{I},mountpoint="/"}} / node_filesystem_size_bytes{{{I},mountpoint="/"}}',
        unit="percentunit", min=0, max=1, thresholds=PCT)

d.row("CPU & load")
d.ts("CPU by mode", [(f'sum by (mode) (rate(node_cpu_seconds_total{{{I},mode!="idle"}}[5m])) / scalar(count(node_cpu_seconds_total{{{I},mode="idle"}}))', "{{mode}}")],
     unit="percentunit", opts={"legend": {"displayMode": "table", "placement": "right", "calcs": ["mean", "max"]}},
     field_overrides=[], max=1)
d.ts("Load average", [(f'node_load1{{{I}}}', "1m"), (f'node_load5{{{I}}}', "5m"), (f'node_load15{{{I}}}', "15m"),
                      (f'count(node_cpu_seconds_total{{mode="idle",{I}}})', "cores")])
d.ts("Pressure stall (PSI)", [(f'rate(node_pressure_cpu_waiting_seconds_total{{{I}}}[5m])', "cpu"),
                              (f'rate(node_pressure_memory_waiting_seconds_total{{{I}}}[5m])', "memory"),
                              (f'rate(node_pressure_io_waiting_seconds_total{{{I}}}[5m])', "io")], unit="percentunit")
d.ts("Context switches / interrupts", [(f'rate(node_context_switches_total{{{I}}}[5m])', "ctx switches"),
                                       (f'rate(node_intr_total{{{I}}}[5m])', "interrupts")], unit="ops")

d.row("Memory")
d.ts("Memory breakdown", [
    (f'node_memory_MemTotal_bytes{{{I}}} - node_memory_MemAvailable_bytes{{{I}}}', "used"),
    (f'node_memory_Cached_bytes{{{I}}} + node_memory_Buffers_bytes{{{I}}}', "cache+buffers"),
    (f'node_memory_MemAvailable_bytes{{{I}}}', "available"),
    (f'node_zfs_arc_size{{{I}}}', "ZFS ARC"),
], unit="bytes")
d.ts("Swap & OOM", [(f'node_memory_SwapTotal_bytes{{{I}}} - node_memory_SwapFree_bytes{{{I}}}', "swap used"),
                    (f'rate(node_vmstat_pswpin[5m]) * 4096', "swap in B/s"),
                    (f'increase(node_vmstat_oom_kill{{{I}}}[5m])', "OOM kills")], unit="bytes")

d.row("Disk space")
d.bars("Filesystem usage", [(f'1 - node_filesystem_avail_bytes{{{I},{FS}}} / node_filesystem_size_bytes{{{I},{FS}}}', "{{mountpoint}}")],
       w=12, unit="percentunit", min=0, max=1, thresholds=PCT)
d.table("Filesystems", [f'node_filesystem_size_bytes{{{I},{FS}}}', f'node_filesystem_avail_bytes{{{I},{FS}}}',
                        f'node_filesystem_files_free{{{I},{FS}}} / node_filesystem_files{{{I},{FS}}}'],
        w=12, organize={"excludeByName": {"Time": True, "instance": True, "job": True, "__name__": True},
                        "renameByName": {"Value #A": "Size", "Value #B": "Free", "Value #C": "Inodes free"}},
        field_overrides=[{"matcher": {"id": "byName", "options": "Size"}, "properties": [{"id": "unit", "value": "bytes"}]},
                         {"matcher": {"id": "byName", "options": "Free"}, "properties": [{"id": "unit", "value": "bytes"}]},
                         {"matcher": {"id": "byName", "options": "Inodes free"}, "properties": [{"id": "unit", "value": "percentunit"}]}])
d.ts("Free space forecast (root, 24h ahead)", [
    (f'node_filesystem_avail_bytes{{{I},mountpoint="/"}}', "free now"),
    (f'predict_linear(node_filesystem_avail_bytes{{{I},mountpoint="/"}}[6h], 86400)', "predicted in 24h")], unit="bytes", w=24, h=6)

d.row("Disk I/O")
DEV = 'device!~"dm-.*|loop.*|sr.*|zd.*"'
d.ts("Throughput", [(f'rate(node_disk_read_bytes_total{{{I},{DEV}}}[5m])', "{{device}} read"),
                    (f'-rate(node_disk_written_bytes_total{{{I},{DEV}}}[5m])', "{{device}} write")], unit="Bps")
d.ts("IOPS", [(f'rate(node_disk_reads_completed_total{{{I},{DEV}}}[5m])', "{{device}} read"),
              (f'-rate(node_disk_writes_completed_total{{{I},{DEV}}}[5m])', "{{device}} write")], unit="iops")
d.ts("Utilisation (busy time)", [(f'rate(node_disk_io_time_seconds_total{{{I},{DEV}}}[5m])', "{{device}}")],
     unit="percentunit", max=1, thresholds=PCT)
d.ts("Average latency", [
    (f'rate(node_disk_read_time_seconds_total{{{I},{DEV}}}[5m]) / rate(node_disk_reads_completed_total{{{I},{DEV}}}[5m])', "{{device}} read"),
    (f'rate(node_disk_write_time_seconds_total{{{I},{DEV}}}[5m]) / rate(node_disk_writes_completed_total{{{I},{DEV}}}[5m])', "{{device}} write")],
    unit="s")

d.row("SMART (physical hosts)")
d.table("Drive health", [f'smartctl_device_smart_status{{{I}}}', f'smartctl_device_temperature{{{I},temperature_type="current"}}',
                         f'smartctl_device_power_on_seconds{{{I}}}', f'smartctl_device_percentage_used{{{I}}}',
                         f'smartctl_device{{{I}}}'],
        organize={"excludeByName": {"Time": True, "instance": True, "job": True, "__name__": True, "Value #E": True,
                                    "temperature_type": True},
                  "renameByName": {"Value #A": "SMART OK", "Value #B": "Temp", "Value #C": "Power-on",
                                   "Value #D": "Wear %"}},
        field_overrides=[{"matcher": {"id": "byName", "options": "SMART OK"},
                          "properties": [{"id": "mappings", "value": [{"type": "value", "options": {
                              "0": {"text": "FAILING", "color": "red"}, "1": {"text": "PASSED", "color": "green"}}}]},
                                         {"id": "custom.cellOptions", "value": {"type": "color-background"}}]},
                         {"matcher": {"id": "byName", "options": "Temp"}, "properties": [{"id": "unit", "value": "celsius"}]},
                         {"matcher": {"id": "byName", "options": "Power-on"}, "properties": [{"id": "unit", "value": "s"}]}])
d.ts("Drive temperature", [(f'smartctl_device_temperature{{{I},temperature_type="current"}}', "{{device}}")],
     unit="celsius", thresholds=[(50, "orange"), (60, "red")], w=12)
d.ts("Hardware sensors", [(f'node_hwmon_temp_celsius{{{I}}}', "{{chip}} {{sensor}}")], unit="celsius",
     thresholds=[(75, "orange"), (90, "red")], w=12)

d.row("Processes & systemd")
d.ts("Processes", [(f'node_procs_running{{{I}}}', "running"), (f'node_procs_blocked{{{I}}}', "blocked (D state)"),
                   (f'node_processes_threads{{{I}}}', "threads")], w=8)
d.ts("Forks/s", [(f'rate(node_forks_total{{{I}}}[5m])', "forks")], w=8)
d.ts("File descriptors", [(f'node_filefd_allocated{{{I}}}', "allocated"), (f'node_filefd_maximum{{{I}}}', "max")], w=8)
d.table("Failed / activating units", f'systemd_unit_state{{{I},state=~"failed|activating"}} == 1', w=12,
        organize={"excludeByName": {"Time": True, "Value": True, "instance": True, "job": True, "__name__": True}})
d.bars("Top units by tasks", [(f'topk(15, systemd_unit_tasks_current{{{I}}})', "{{name}}")], w=12)

d.row("Network")
NIC = 'device!~"lo|veth.*|cni.*|flannel.*|vnet.*|br-.*|docker.*|podman.*"'
d.ts("Traffic", [(f'rate(node_network_receive_bytes_total{{{I},{NIC}}}[5m])', "{{device}} rx"),
                 (f'-rate(node_network_transmit_bytes_total{{{I},{NIC}}}[5m])', "{{device}} tx")], unit="Bps")
d.ts("Errors & drops", [(f'rate(node_network_receive_errs_total{{{I},{NIC}}}[5m])', "{{device}} rx err"),
                        (f'rate(node_network_transmit_errs_total{{{I},{NIC}}}[5m])', "{{device}} tx err"),
                        (f'rate(node_network_receive_drop_total{{{I},{NIC}}}[5m])', "{{device}} rx drop")], unit="pps")
d.ts("TCP connections", [(f'node_netstat_Tcp_CurrEstab{{{I}}}', "established"),
                         (f'node_tcp_connection_states{{{I},state="time_wait"}}', "time_wait")])
d.ts("Ping to peers", [(f'ping_rtt_mean_seconds{{{I},ip_version="4"}}', "{{target}}")], unit="s")
dashboards.append((d, "Homelab"))

# ==========================================================================
# 3. Service dashboards
# ==========================================================================
# ---- PostgreSQL ----
d = Dash("postgres", "PostgreSQL", tags=["homelab", "service", "database"],
         variables=[("instance", 'label_values(pg_up, instance)')])
I = 'instance=~"$instance"'
d.stat("Up", [(f'pg_up{{{I}}}', "{{instance}}")], w=6, mappings=UP,
       field_overrides=[{"matcher": {"id": "byFrameRefID", "options": "A"}, "properties": [
           {"id": "thresholds", "value": {"mode": "absolute", "steps": [{"color": "red", "value": None}, {"color": "green", "value": 1}]}}]}])
d.bars("Connections vs max", [(f'sum by (instance) (pg_stat_activity_count{{{I}}}) / on (instance) pg_settings_max_connections{{{I}}}', "{{instance}}")],
       w=9, h=4, unit="percentunit", min=0, max=1, thresholds=PCT)
d.bars("Database sizes", [(f'pg_database_size_bytes{{{I},datname!~"template.*"}}', "{{instance}}/{{datname}}")], w=9, h=8, unit="bytes")
d.ts("Transactions/s", [(f'sum by (instance) (rate(pg_stat_database_xact_commit{{{I}}}[5m]))', "{{instance}} commit"),
                        (f'sum by (instance) (rate(pg_stat_database_xact_rollback{{{I}}}[5m]))', "{{instance}} rollback")], unit="ops")
d.ts("Connections by state", [(f'sum by (instance, state) (pg_stat_activity_count{{{I}}})', "{{instance}} {{state}}")])
d.ts("Cache hit ratio", [(f'sum by (instance) (rate(pg_stat_database_blks_hit{{{I}}}[5m])) / (sum by (instance) (rate(pg_stat_database_blks_hit{{{I}}}[5m])) + sum by (instance) (rate(pg_stat_database_blks_read{{{I}}}[5m])))', "{{instance}}")],
     unit="percentunit", max=1)
d.ts("Rows/s", [(f'sum by (instance) (rate(pg_stat_database_tup_fetched{{{I}}}[5m]))', "{{instance}} fetched"),
                (f'sum by (instance) (rate(pg_stat_database_tup_inserted{{{I}}}[5m]))', "{{instance}} inserted"),
                (f'sum by (instance) (rate(pg_stat_database_tup_updated{{{I}}}[5m]))', "{{instance}} updated"),
                (f'sum by (instance) (rate(pg_stat_database_tup_deleted{{{I}}}[5m]))', "{{instance}} deleted")], unit="ops")
d.ts("Deadlocks & conflicts", [(f'sum by (instance) (increase(pg_stat_database_deadlocks{{{I}}}[5m]))', "{{instance}} deadlocks"),
                               (f'sum by (instance) (increase(pg_stat_database_conflicts{{{I}}}[5m]))', "{{instance}} conflicts")])
d.ts("Temp bytes", [(f'sum by (instance) (rate(pg_stat_database_temp_bytes{{{I}}}[5m]))', "{{instance}}")], unit="Bps")
dashboards.append((d, "Services"))

# ---- MariaDB ----
d = Dash("mysql", "MariaDB (kuma)", tags=["homelab", "service", "database"])
d.stat("Up", 'mysql_up', mappings=UP, field_overrides=[{"matcher": {"id": "byFrameRefID", "options": "A"}, "properties": [
    {"id": "thresholds", "value": {"mode": "absolute", "steps": [{"color": "red", "value": None}, {"color": "green", "value": 1}]}}]}])
d.stat("Uptime", 'mysql_global_status_uptime', unit="s", opts={"colorMode": "none"})
d.stat("Connections", 'mysql_global_status_threads_connected', opts={"colorMode": "none"})
d.stat("Max connections", 'mysql_global_variables_max_connections', opts={"colorMode": "none"})
d.stat("Buffer pool", 'mysql_global_variables_innodb_buffer_pool_size', unit="bytes", opts={"colorMode": "none"})
d.stat("Slow queries", 'mysql_global_status_slow_queries', thresholds=[(1, "orange")])
d.ts("Queries/s", [('rate(mysql_global_status_queries[5m])', "queries"),
                   ('sum by (command) (rate(mysql_global_status_commands_total{command=~"select|insert|update|delete"}[5m]))', "{{command}}")], unit="ops")
d.ts("Threads", [('mysql_global_status_threads_connected', "connected"), ('mysql_global_status_threads_running', "running")])
d.ts("InnoDB buffer pool hit ratio", [('1 - rate(mysql_global_status_innodb_buffer_pool_reads[5m]) / rate(mysql_global_status_innodb_buffer_pool_read_requests[5m])', "hit ratio")], unit="percentunit", max=1)
d.ts("Network", [('rate(mysql_global_status_bytes_received[5m])', "in"), ('-rate(mysql_global_status_bytes_sent[5m])', "out")], unit="Bps")
dashboards.append((d, "Services"))

# ---- nginx ----
d = Dash("nginx", "nginx", tags=["homelab", "service", "web"], variables=[("instance", 'label_values(nginx_up, instance)')])
I = 'instance=~"$instance"'
d.bars("Up", [(f'nginx_up{{{I}}}', "{{instance}}")], w=8, h=8, mappings=UP,
       field_overrides=[{"matcher": {"id": "byFrameRefID", "options": "A"}, "properties": [
           {"id": "thresholds", "value": {"mode": "absolute", "steps": [{"color": "red", "value": None}, {"color": "green", "value": 1}]}}]}])
d.ts("Requests/s", [(f'rate(nginx_http_requests_total{{{I}}}[5m])', "{{instance}}")], w=16, unit="reqps")
d.ts("Active connections", [(f'nginx_connections_active{{{I}}}', "{{instance}}")])
d.ts("Connection states", [(f'nginx_connections_reading{{{I}}}', "{{instance}} reading"),
                           (f'nginx_connections_writing{{{I}}}', "{{instance}} writing"),
                           (f'nginx_connections_waiting{{{I}}}', "{{instance}} waiting")])
d.ts("Dropped connections/s", [(f'rate(nginx_connections_accepted{{{I}}}[5m]) - rate(nginx_connections_handled{{{I}}}[5m])', "{{instance}}")],
     thresholds=[(0.1, "red")], w=24, h=6)
dashboards.append((d, "Services"))

# ---- HAProxy (linode edge) ----
d = Dash("haproxy", "HAProxy (linode edge)", tags=["homelab", "service", "web"])
d.table("Backends", ['haproxy_backend_status{state="UP"}', 'haproxy_backend_active_servers',
                     'sum by (proxy) (rate(haproxy_backend_http_responses_total[5m]))'], h=7,
        organize={"excludeByName": {"Time": True, "instance": True, "job": True, "state": True, "__name__": True},
                  "renameByName": {"Value #A": "UP", "Value #B": "Servers", "Value #C": "req/s"}},
        field_overrides=[{"matcher": {"id": "byName", "options": "UP"},
                          "properties": [{"id": "mappings", "value": UP},
                                         {"id": "custom.cellOptions", "value": {"type": "color-background"}}]}])
d.ts("Requests/s by frontend", [('rate(haproxy_frontend_http_requests_total[5m])', "{{proxy}}")], unit="reqps")
d.ts("Responses by code (backends)", [('sum by (code) (rate(haproxy_backend_http_responses_total[5m]))', "{{code}}")], unit="reqps")
d.ts("Current sessions", [('haproxy_frontend_current_sessions', "{{proxy}}")])
d.ts("Backend response time", [('haproxy_backend_response_time_average_seconds', "{{proxy}}")], unit="s")
d.ts("Denied / rejected connections", [('rate(haproxy_frontend_denied_connections_total[5m])', "{{proxy}} denied"),
                                        ('rate(haproxy_frontend_connections_rate_max[5m])', "{{proxy}} conn rate")])
d.ts("Bytes", [('sum(rate(haproxy_frontend_bytes_in_total[5m]))', "in"), ('-sum(rate(haproxy_frontend_bytes_out_total[5m]))', "out")], unit="Bps")
d.ts("fail2ban bans", [('f2b_jail_banned_current', "{{jail}} banned"), ('rate(f2b_jail_failed_total[5m])', "{{jail}} failures/s")], w=24)
dashboards.append((d, "Services"))

# ---- BIND (genesis DNS) ----
d = Dash("bind", "BIND DNS (genesis)", tags=["homelab", "service", "network"])
d.stat("Up", 'bind_up', mappings=UP, field_overrides=[{"matcher": {"id": "byFrameRefID", "options": "A"}, "properties": [
    {"id": "thresholds", "value": {"mode": "absolute", "steps": [{"color": "red", "value": None}, {"color": "green", "value": 1}]}}]}])
d.stat("LAN resolve probe", 'probe_success{job="dns"}', mappings=UP, field_overrides=[{"matcher": {"id": "byFrameRefID", "options": "A"}, "properties": [
    {"id": "thresholds", "value": {"mode": "absolute", "steps": [{"color": "red", "value": None}, {"color": "green", "value": 1}]}}]}])
d.stat("Probe latency", 'probe_dns_lookup_time_seconds{job="dns"}', unit="s", opts={"colorMode": "none"})
d.stat("Queries/s", 'sum(rate(bind_incoming_queries_total[5m]))', unit="reqps", opts={"colorMode": "none"})
d.stat("SERVFAIL/s", 'sum(rate(bind_responses_total{result="SERVFAIL"}[5m])) or vector(0)', thresholds=[(1, "orange")])
d.stat("Uptime", 'time() - bind_boot_time_seconds', unit="s", opts={"colorMode": "none"})
d.ts("Incoming queries by type", [('sum by (type) (rate(bind_incoming_queries_total[5m]))', "{{type}}")], unit="reqps")
d.ts("Responses by result", [('sum by (result) (rate(bind_responses_total[5m]))', "{{result}}")], unit="reqps")
d.ts("Resolver queries (upstream)", [('sum by (view) (rate(bind_resolver_queries_total[5m]))', "{{view}}")], unit="reqps")
d.ts("Resolver errors", [('sum by (error) (rate(bind_resolver_response_errors_total[5m]))', "{{error}}")], unit="reqps")
dashboards.append((d, "Services"))

# ---- Gitea ----
d = Dash("gitea", "Gitea", tags=["homelab", "service"])
for t, e in [("Repos", "gitea_repositories"), ("Users", "gitea_users"), ("Orgs", "gitea_organizations"),
             ("Issues", "gitea_issues"), ("PRs", "gitea_pull_requests"), ("Actions runners", "gitea_actions_runners or vector(0)")]:
    d.stat(t, e, opts={"colorMode": "none"})
d.ts("Activity", [("rate(gitea_actions[1h])*3600", "actions/h"), ("rate(gitea_comments[1h])*3600", "comments/h")])
d.ts("Process", [('process_resident_memory_bytes{job="gitea"}', "RSS")], unit="bytes")
d.ts("Goroutines", [('go_goroutines{job="gitea"}', "goroutines")])
d.ts("CPU", [('rate(process_cpu_seconds_total{job="gitea"}[5m])', "cores")])
dashboards.append((d, "Services"))

# ---- Immich ----
d = Dash("immich", "Immich", tags=["homelab", "service"])
d.stat("API up", 'up{job="immich"}', mappings=UP, field_overrides=[{"matcher": {"id": "byFrameRefID", "options": "A"}, "properties": [
    {"id": "thresholds", "value": {"mode": "absolute", "steps": [{"color": "red", "value": None}, {"color": "green", "value": 1}]}}]}])
d.stat("Workers up", 'up{job="immich-microservices"}', mappings=UP, field_overrides=[{"matcher": {"id": "byFrameRefID", "options": "A"}, "properties": [
    {"id": "thresholds", "value": {"mode": "absolute", "steps": [{"color": "red", "value": None}, {"color": "green", "value": 1}]}}]}])
d.stat("Public site", 'probe_success{instance="https://immich.thehellings.com/"}', mappings=UP,
       field_overrides=[{"matcher": {"id": "byFrameRefID", "options": "A"}, "properties": [
           {"id": "thresholds", "value": {"mode": "absolute", "steps": [{"color": "red", "value": None}, {"color": "green", "value": 1}]}}]}])
d.stat("Media disk free", 'node_filesystem_avail_bytes{instance="immich",mountpoint="/data"}', unit="bytes", opts={"colorMode": "none"})
d.stat("Server RSS", 'process_resident_memory_bytes{job="immich"}', unit="bytes", opts={"colorMode": "none"})
d.stat("Worker RSS", 'process_resident_memory_bytes{job="immich-microservices"}', unit="bytes", opts={"colorMode": "none"})
d.ts("API requests/s by route", [('topk(10, sum by (http_route) (rate(http_server_duration_milliseconds_count{job="immich"}[5m])))', "{{http_route}}")], unit="reqps")
d.ts("API p95 latency", [('histogram_quantile(0.95, sum by (le) (rate(http_server_duration_milliseconds_bucket{job="immich"}[5m])))', "p95")], unit="ms")
d.ts("Job queue", [('sum by (queue) ({__name__=~"immich_queues_.*_pending|immich_jobs_.*active.*"})', "{{__name__}} {{queue}}")])
d.ts("Event loop lag / heap", [('nodejs_eventloop_lag_seconds', "{{job}} lag")], unit="s")
dashboards.append((d, "Services"))

# ---- Grafana / nixbot / k8s supervisor misc -> "Apps" ----
d = Dash("nixbot", "nixbot CI (jeremiah)", tags=["homelab", "service", "ci"])
d.stat("Queue depth", 'nixbot_queue_depth', thresholds=[(10, "orange"), (50, "red")])
d.stat("Oldest active build", 'nixbot_builds_oldest_active_age_seconds', unit="s", thresholds=[(3600, "orange"), (14400, "red")])
d.stat("Projects enabled", 'nixbot_projects{state="enabled"}', opts={"colorMode": "none"})
d.stat("Builds OK (24h)", 'increase(nixbot_builds{status="succeeded"}[24h])', decimals=0, opts={"colorMode": "none"})
d.stat("Builds failed (24h)", 'increase(nixbot_builds{status="failed"}[24h])', decimals=0, thresholds=[(1, "orange")])
d.stat("Eval failures (24h)", 'increase(nixbot_attributes{status="failed_eval"}[24h])', decimals=0, thresholds=[(1, "orange")])
d.ts("Builds/h by status", [('sum by (status) (rate(nixbot_builds[1h])) * 3600', "{{status}}")])
d.ts("Queue depth", [('nixbot_queue_depth', "depth")])
d.ts("Mean build / eval duration", [('rate(nixbot_build_duration_seconds_sum[1h]) / rate(nixbot_build_duration_seconds_count[1h])', "build"),
                                    ('rate(nixbot_eval_duration_seconds_sum[1h]) / rate(nixbot_eval_duration_seconds_count[1h])', "eval")], unit="s")
d.ts("Work queue", [('sum by (kind, status) (nixbot_work_queue)', "{{kind}} {{status}}")])
dashboards.append((d, "Services"))

# ---- Backups ----
d = Dash("backups", "Backups", tags=["homelab", "service"])
d.stat("Repos tracked", 'count(restic_last_success_timestamp_seconds) or vector(0)', opts={"colorMode": "none"})
d.stat("Stale (>26h)", 'count(time() - restic_last_success_timestamp_seconds > 93600) or vector(0)', thresholds=[(1, "red")])
d.stat("Failed backup units", 'count(systemd_unit_state{name=~"restic-backups-.*\\\\.service|.*-backup\\\\.service",state="failed"} == 1) or vector(0)', thresholds=[(1, "red")])
d.table("Last successful backup", 'time() - restic_last_success_timestamp_seconds', w=12, h=10,
        organize={"excludeByName": {"Time": True, "job": True, "instance": True}, "renameByName": {"Value": "Age"}},
        field_overrides=[{"matcher": {"id": "byName", "options": "Age"}, "properties": [
            {"id": "unit", "value": "s"}, {"id": "custom.cellOptions", "value": {"type": "color-background"}},
            {"id": "thresholds", "value": {"mode": "absolute", "steps": [
                {"color": "green", "value": None}, {"color": "orange", "value": 86400}, {"color": "red", "value": 93600}]}}]}])
d.table("Backup timers (last trigger)", 'time() - systemd_timer_last_trigger_seconds{name=~"restic-backups-.*|.*backup.*"}', w=12, h=10,
        organize={"excludeByName": {"Time": True, "job": True}, "renameByName": {"Value": "Since last run"}},
        field_overrides=[{"matcher": {"id": "byName", "options": "Since last run"}, "properties": [{"id": "unit", "value": "s"}]}])
d.ts("Backup duration", [('restic_last_run_duration_seconds', "{{repository}}")], unit="s", w=24)
dashboards.append((d, "Services"))

# ==========================================================================
# 4. Appliances
# ==========================================================================
d = Dash("proxmox", "Proxmox VE", tags=["homelab", "appliance"], variables=[("node", 'label_values(pve_node_info, name)')])
d.row("Nodes")
d.table("Nodes", ['pve_up{id=~"node/.*"}', 'pve_cpu_usage_ratio{id=~"node/.*"}',
                  'pve_memory_usage_bytes{id=~"node/.*"} / pve_memory_size_bytes{id=~"node/.*"}',
                  'pve_uptime_seconds{id=~"node/.*"}'], h=6,
        organize={"excludeByName": {"Time": True, "job": True, "instance": True, "pve_cluster": True},
                  "renameByName": {"Value #A": "Up", "Value #B": "CPU", "Value #C": "Memory", "Value #D": "Uptime"}},
        field_overrides=[{"matcher": {"id": "byName", "options": "Up"}, "properties": [{"id": "mappings", "value": UP},
                          {"id": "custom.cellOptions", "value": {"type": "color-background"}}]},
                         *[{"matcher": {"id": "byName", "options": n}, "properties": [
                             {"id": "unit", "value": "percentunit"}, {"id": "max", "value": 1},
                             {"id": "custom.cellOptions", "value": {"type": "gauge", "mode": "lcd"}},
                             {"id": "thresholds", "value": {"mode": "absolute", "steps": [
                                 {"color": "green", "value": None}, {"color": "orange", "value": 0.8}, {"color": "red", "value": 0.9}]}}]}
                           for n in ("CPU", "Memory")],
                         {"matcher": {"id": "byName", "options": "Uptime"}, "properties": [{"id": "unit", "value": "s"}]}])
d.ts("Node CPU", [('pve_cpu_usage_ratio{id=~"node/.*"}', "{{id}}")], unit="percentunit", max=1, thresholds=PCT)
d.ts("Node memory", [('pve_memory_usage_bytes{id=~"node/.*"} / pve_memory_size_bytes{id=~"node/.*"}', "{{id}}")],
     unit="percentunit", max=1, thresholds=PCT)
d.row("Storage")
d.bars("Storage usage", [('pve_disk_usage_bytes{id=~"storage/.*"} / pve_disk_size_bytes{id=~"storage/.*"} > 0', "{{id}}")],
       w=24, h=8, unit="percentunit", min=0, max=1, thresholds=PCT)
d.row("Guests")
d.table("Guests", ['pve_up{id=~"(qemu|lxc)/.*"} * on (id) group_left(name, node) pve_guest_info',
                   'pve_cpu_usage_ratio{id=~"(qemu|lxc)/.*"}', 'pve_memory_usage_bytes{id=~"(qemu|lxc)/.*"}',
                   'pve_memory_size_bytes{id=~"(qemu|lxc)/.*"}', 'pve_uptime_seconds{id=~"(qemu|lxc)/.*"}'], h=12,
        organize={"excludeByName": {"Time": True, "job": True, "instance": True, "pve_cluster": True, "type": True, "template": True, "tags": True},
                  "renameByName": {"Value #A": "Running", "Value #B": "CPU", "Value #C": "Mem used", "Value #D": "Mem size", "Value #E": "Uptime"}},
        field_overrides=[{"matcher": {"id": "byName", "options": "Running"}, "properties": [{"id": "mappings", "value": UP},
                          {"id": "custom.cellOptions", "value": {"type": "color-background"}}]},
                         {"matcher": {"id": "byName", "options": "CPU"}, "properties": [{"id": "unit", "value": "percentunit"}]},
                         {"matcher": {"id": "byName", "options": "Mem used"}, "properties": [{"id": "unit", "value": "bytes"}]},
                         {"matcher": {"id": "byName", "options": "Mem size"}, "properties": [{"id": "unit", "value": "bytes"}]},
                         {"matcher": {"id": "byName", "options": "Uptime"}, "properties": [{"id": "unit", "value": "s"}]}])
d.ts("Top guests by CPU", [('topk(10, pve_cpu_usage_ratio{id=~"(qemu|lxc)/.*"} * on (id) group_left(name) pve_guest_info)', "{{name}}")], unit="percentunit")
d.ts("Top guests by disk I/O", [('topk(10, rate(pve_disk_read_bytes{id=~"(qemu|lxc)/.*"}[5m]) + rate(pve_disk_written_bytes{id=~"(qemu|lxc)/.*"}[5m]))', "{{id}}")], unit="Bps")
d.ts("Top guests by network", [('topk(10, rate(pve_network_receive_bytes{id=~"(qemu|lxc)/.*"}[5m]) + rate(pve_network_transmit_bytes{id=~"(qemu|lxc)/.*"}[5m]))', "{{id}}")], unit="Bps", w=24)
dashboards.append((d, "Appliances"))

# ---- TrueNAS (graphite bridge: scale_nas1_*) ----
d = Dash("truenas", "TrueNAS (nas1)", tags=["homelab", "appliance", "storage"])
d.stat("Uptime", 'scale_nas1_system_uptime_uptime', unit="s", opts={"colorMode": "none"})
d.stat("Load 15m", 'scale_nas1_system_load_load15', thresholds=[(8, "orange"), (16, "red")], decimals=2)
d.stat("Memory used", '1 - scale_nas1_truenas_meminfo_available_available / scale_nas1_truenas_meminfo_total_total',
       unit="percentunit", thresholds=[(0.9, "orange"), (0.95, "red")])
d.stat("ARC size", 'scale_nas1_truenas_arcstats_size_size', unit="decmbytes", opts={"colorMode": "none"})
d.stat("CPU temp", 'scale_nas1_cputemp_temperatures_cpu', unit="celsius", thresholds=[(75, "orange"), (85, "red")])
d.stat("Restic server up", 'up{job="restic_backups"}', mappings=UP, field_overrides=[{"matcher": {"id": "byFrameRefID", "options": "A"}, "properties": [
    {"id": "thresholds", "value": {"mode": "absolute", "steps": [{"color": "red", "value": None}, {"color": "green", "value": 1}]}}]}])
d.ts("CPU usage", [('scale_nas1_truenas_cpu_usage_cpu_cpu', "total")], unit="percent", max=100, thresholds=PCT100)
d.ts("Load", [('scale_nas1_system_load_load1', "1m"), ('scale_nas1_system_load_load5', "5m"), ('scale_nas1_system_load_load15', "15m")])
d.ts("Disk busy %", [('{__name__=~"scale_nas1_truenas_disk_stats_busy_.*"}', "{{__name__}}")], unit="percent",
     opts={"legend": {"displayMode": "hidden", "placement": "bottom"}}, thresholds=PCT100)
d.ts("Disk ops (read+write)", [('{__name__=~"scale_nas1_truenas_disk_stats_ops_.*"}', "{{__name__}}")], unit="iops",
     opts={"legend": {"displayMode": "hidden", "placement": "bottom"}})
d.ts("ZFS ARC", [('scale_nas1_truenas_arcstats_size_size', "size"), ('scale_nas1_truenas_arcstats_free_free', "free"),
                 ('scale_nas1_truenas_arcstats_avail_avail', "avail")], unit="decmbytes")
d.ts("ARC hit rates", [('scale_nas1_truenas_arcstats_dmh_p_dmh', "demand metadata hit %"),
                       ('scale_nas1_truenas_arcstats_ddh_p_ddh', "demand data hit %"),
                       ('scale_nas1_truenas_arcstats_l2hit_p_l2hit', "L2ARC hit %")], unit="percent")
dashboards.append((d, "Appliances"))

# ---- Network: Arista + UniFi + printer ----
d = Dash("network", "Network (Arista, UniFi, printer)", tags=["homelab", "appliance", "network"])
d.row("Arista DCS-7050QX")
d.stat("Uptime", 'sysUpTime{job="snmp-arista"} / 100', unit="s", opts={"colorMode": "none"})
d.stat("Ports up", 'count(ifOperStatus{job="snmp-arista"} == 1)', opts={"colorMode": "none"})
d.stat("SNMP scrape", 'up{job="snmp-arista"}', mappings=UP, field_overrides=[{"matcher": {"id": "byFrameRefID", "options": "A"}, "properties": [
    {"id": "thresholds", "value": {"mode": "absolute", "steps": [{"color": "red", "value": None}, {"color": "green", "value": 1}]}}]}])
d.stat("Max CPU", 'max(hrProcessorLoad{job="snmp-arista"})', unit="percent", thresholds=PCT100)
d.stat("Interface errors/s", 'sum(rate(ifInErrors{job="snmp-arista"}[5m]) + rate(ifOutErrors{job="snmp-arista"}[5m])) or vector(0)', thresholds=[(0.1, "orange"), (1, "red")])
d.stat("Max optic temp", 'max(ddmStatusTemperature{job="snmp-arista"})', unit="celsius", thresholds=[(60, "orange"), (70, "red")])
d.ts("Port traffic in", [('rate(ifHCInOctets{job="snmp-arista"}[5m]) * 8 * on (ifIndex) group_left() (ifOperStatus{job="snmp-arista"} == 1)', "{{ifName}}{{ifDescr}}")], unit="bps")
d.ts("Port traffic out", [('rate(ifHCOutOctets{job="snmp-arista"}[5m]) * 8 * on (ifIndex) group_left() (ifOperStatus{job="snmp-arista"} == 1)', "{{ifName}}{{ifDescr}}")], unit="bps")
d.ts("Errors & discards", [('rate(ifInErrors{job="snmp-arista"}[5m]) > 0', "{{ifName}} in err"),
                           ('rate(ifOutErrors{job="snmp-arista"}[5m]) > 0', "{{ifName}} out err"),
                           ('rate(ifInDiscards{job="snmp-arista"}[5m]) > 0', "{{ifName}} in discard")], unit="pps")
d.ts("Optic Rx power", [('ddmStatusRxPow{job="snmp-arista"}', "{{ifAlias}} (if {{ifIndex}})")], unit="dBm")
d.row("UniFi (unpoller)")
d.stat("Devices", 'count(unpoller_device_uptime_seconds) or vector(0)', opts={"colorMode": "none"})
d.stat("WiFi clients", 'count(unpoller_client_uptime_seconds{wired="false"}) or vector(0)', opts={"colorMode": "none"})
d.stat("Wired clients", 'count(unpoller_client_uptime_seconds{wired="true"}) or vector(0)', opts={"colorMode": "none"})
d.stat("UDM CPU", 'max(unpoller_device_cpu_utilization_ratio{type="udm"}) or max(unpoller_device_cpu_utilization_ratio)', unit="percentunit", thresholds=PCT)
d.stat("UDM memory", 'max(unpoller_device_memory_utilization_ratio{type="udm"}) or max(unpoller_device_memory_utilization_ratio)', unit="percentunit", thresholds=PCT)
d.stat("WAN latency", 'max(unpoller_device_speedtest_latency_seconds) or max(unpoller_device_uplink_latency_seconds)', unit="s", opts={"colorMode": "none"})
d.ts("WAN throughput", [('sum(rate(unpoller_device_wan_receive_bytes_total[5m]))', "rx"),
                        ('-sum(rate(unpoller_device_wan_transmit_bytes_total[5m]))', "tx")], unit="Bps")
d.ts("Top clients", [('topk(10, rate(unpoller_client_receive_bytes_total[5m]) + rate(unpoller_client_transmit_bytes_total[5m]))', "{{name}}")], unit="Bps")
d.ts("UniFi switch port traffic", [('rate(unpoller_device_port_receive_bytes_total[5m]) > 1000', "{{name}} p{{port_num}} rx")], unit="Bps")
d.ts("Clients per AP / SSID", [('count by (essid) (unpoller_client_uptime_seconds{wired="false"})', "{{essid}}")])
d.row("Printer (Lexmark)")
d.bars("Supply levels", [('prtMarkerSuppliesLevel{job="snmp-printer"} / prtMarkerSuppliesMaxCapacity{job="snmp-printer"} >= 0', "{{prtMarkerSuppliesDescription}}")],
       w=12, h=7, unit="percentunit", min=0, max=1,
       field_overrides=[{"matcher": {"id": "byFrameRefID", "options": "A"}, "properties": [
           {"id": "thresholds", "value": {"mode": "absolute", "steps": [
               {"color": "red", "value": None}, {"color": "orange", "value": 0.1}, {"color": "green", "value": 0.25}]}}]}])
d.ts("Pages printed (lifetime)", [('prtMarkerLifeCount{job="snmp-printer"}', "pages")], w=12, h=7)
dashboards.append((d, "Appliances"))

# ==========================================================================
# 5. Kubernetes
# ==========================================================================
d = Dash("kubernetes", "Kubernetes (k3s)", tags=["homelab", "kubernetes"], variables=[("namespace", 'label_values(kube_pod_info, namespace)')])
NS = 'namespace=~"$namespace"'
d.row("Cluster")
d.stat("Nodes ready", 'count(kube_node_status_condition{condition="Ready",status="true"} == 1)', thresholds=[(0, "red"), (3, "green")])
d.stat("Pods running", f'count(kube_pod_status_phase{{phase="Running",{NS}}} == 1)', opts={"colorMode": "none"})
d.stat("Pods pending/failed", f'count(kube_pod_status_phase{{phase=~"Pending|Failed|Unknown",{NS}}} == 1) or vector(0)', thresholds=[(1, "orange")])
d.stat("Restarts (1h)", f'sum(increase(kube_pod_container_status_restarts_total{{{NS}}}[1h])) or vector(0)', decimals=0, thresholds=[(1, "orange"), (10, "red")])
d.stat("etcd leader", 'max(etcd_server_has_leader)', mappings=UP, field_overrides=[{"matcher": {"id": "byFrameRefID", "options": "A"}, "properties": [
    {"id": "thresholds", "value": {"mode": "absolute", "steps": [{"color": "red", "value": None}, {"color": "green", "value": 1}]}}]}])
d.stat("etcd DB size", 'max(etcd_mvcc_db_total_size_in_bytes)', unit="bytes", opts={"colorMode": "none"})
d.row("Workloads")
d.ts("CPU by namespace", [(f'sum by (namespace) (rate(container_cpu_usage_seconds_total{{container!="",{NS}}}[5m]))', "{{namespace}}")], unit="cores")
d.ts("Memory by namespace", [(f'sum by (namespace) (container_memory_working_set_bytes{{container!="",{NS}}})', "{{namespace}}")], unit="bytes")
d.ts("Top pods by CPU", [(f'topk(10, sum by (namespace, pod) (rate(container_cpu_usage_seconds_total{{container!="",{NS}}}[5m])))', "{{namespace}}/{{pod}}")], unit="cores")
d.ts("Top pods by memory", [(f'topk(10, sum by (namespace, pod) (container_memory_working_set_bytes{{container!="",{NS}}}))', "{{namespace}}/{{pod}}")], unit="bytes")
d.table("Not-ready pods", f'sum by (namespace, pod, phase) (kube_pod_status_phase{{phase!="Running",phase!="Succeeded",{NS}}}) > 0', w=12,
        organize={"excludeByName": {"Time": True, "Value": True}})
d.table("Deployments", [f'kube_deployment_spec_replicas{{{NS}}}', f'kube_deployment_status_replicas_available{{{NS}}}'], w=12,
        organize={"excludeByName": {"Time": True, "job": True, "instance": True, "__name__": True},
                  "renameByName": {"Value #A": "Desired", "Value #B": "Available"}})
d.row("Storage (Longhorn)")
d.bars("PVC usage", [(f'kubelet_volume_stats_used_bytes{{{NS}}} / kubelet_volume_stats_capacity_bytes{{{NS}}}', "{{namespace}}/{{persistentvolumeclaim}}")],
       unit="percentunit", min=0, max=1, thresholds=PCT)
d.bars("Longhorn disk usage", [('longhorn_disk_usage_bytes / longhorn_disk_capacity_bytes', "{{node}} {{disk}}")],
       unit="percentunit", min=0, max=1, thresholds=PCT)
d.ts("Longhorn volume robustness", [('longhorn_volume_robustness', "{{volume}}")],
     mappings=[{"type": "value", "options": {"1": {"text": "healthy"}, "2": {"text": "degraded"}, "3": {"text": "faulted"}}}])
d.ts("etcd WAL fsync p99", [('histogram_quantile(0.99, sum by (instance, le) (rate(etcd_disk_wal_fsync_duration_seconds_bucket[5m])))', "{{instance}}")],
     unit="s", thresholds=[(0.1, "orange"), (0.5, "red")])
d.row("Ingress (Traefik)")
d.ts("Requests/s by service", [('topk(10, sum by (service) (rate(traefik_service_requests_total[5m])))', "{{service}}")], unit="reqps")
d.ts("5xx/s by service", [('sum by (service) (rate(traefik_service_requests_total{code=~"5.."}[5m])) > 0', "{{service}}")], unit="reqps")
dashboards.append((d, "Homelab"))

# ==========================================================================
# 6. Monitoring meta
# ==========================================================================
d = Dash("monitoring-health", "Monitoring Health", tags=["homelab", "meta"])
d.stat("Targets up", 'count(up == 1)', opts={"colorMode": "none"})
d.stat("Targets DOWN", 'count(up == 0) or vector(0)', thresholds=[(1, "orange"), (5, "red")])
d.stat("Series in head", 'prometheus_tsdb_head_series', opts={"colorMode": "none"})
d.stat("TSDB size", 'prometheus_tsdb_storage_blocks_bytes + prometheus_tsdb_wal_storage_size_bytes', unit="bytes",
       thresholds=[(400e9, "orange"), (440e9, "red")])
d.stat("Retention reached back", 'time() - prometheus_tsdb_lowest_timestamp_seconds', unit="s", opts={"colorMode": "none"})
d.stat("Alert notifications failing", 'sum(rate(alertmanager_notifications_failed_total[10m])) or vector(0)', thresholds=[(0.0001, "red")])
d.table("Down targets", 'up == 0', h=8, organize={"excludeByName": {"Time": True, "Value": True, "__name__": True}})
d.ts("Samples ingested/s", [('rate(prometheus_tsdb_head_samples_appended_total[5m])', "samples/s")])
d.ts("Scrape duration by job (max)", [('max by (job) (scrape_duration_seconds)', "{{job}}")], unit="s")
dashboards.append((d, "Homelab"))


if __name__ == "__main__":
    import shutil
    if OUT.exists():
        shutil.rmtree(OUT)
    for dash, folder in dashboards:
        print("wrote", dash.write(folder).relative_to(OUT.parent))
