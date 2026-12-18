#!/usr/bin/env python3
"""Generates manifests/monitoring/config.yaml (Prometheus scrape config).

Edit the inventory below and re-run:  python3 manifests/monitoring/gen-config.py
"""
import json, pathlib

HERE = pathlib.Path(__file__).parent
N = ".nebula.thehellings.com"

# NixOS hosts (all scraped over Nebula so roaming/off-site hosts work too)
NIXOS = ["genesis", "hosea", "isaiah", "jeremiah", "zeke", "exodus",
         "gitea", "immich", "kuma", "money", "linode"]
PHYSICAL = ["genesis", "hosea", "isaiah", "jeremiah", "zeke", "exodus"]  # smartctl
K3S = ["isaiah", "jeremiah", "zeke"]
NGINX = ["hosea", "immich", "jeremiah", "kuma", "money", "linode", "gitea"]
POSTGRES = ["hosea", "immich", "jeremiah", "gitea", "linode"]
MYSQL = ["kuma"]
BIND = ["genesis"]
FAIL2BAN = ["linode"]

# Non-NixOS infrastructure, probed via blackbox ICMP + HTTP
INFRA = {
    "10.42.0.3": "openwrt",
    "10.42.0.4": "pve1",
    "10.42.0.5": "arista",
    "10.42.1.1": "udm",
    "10.42.1.3": "printer",
    "10.42.1.4": "chronicles",
    "10.42.1.14": "nas1",
    "10.42.1.15": "pve2",
    "10.42.1.16": "pve3",
    "10.42.1.17": "pve4",
    "10.42.2.89": "mattermost",
    "10.42.2.155": "homeassistant",
    "10.42.3.58": "usw-pro-hd-24",
    "10.42.6.2": "bmc2",
}
HTTP_APPLIANCES = {
    "https://10.42.0.4:8006/": "pve1",
    "https://10.42.1.15:8006/": "pve2",
    "https://10.42.1.16:8006/": "pve3",
    "https://10.42.1.17:8006/": "pve4",
    "https://10.42.1.14/": "nas1",
    "https://10.42.1.4:5001/": "chronicles",
    "https://10.42.1.1/": "udm",
    "http://10.42.0.3/": "openwrt",
    "http://10.42.2.155:8123/": "homeassistant",
    "http://10.42.2.89:8065/": "mattermost",
}
PUBLIC_SITES = [
    "https://thehellings.com/",
    "https://src.thehellings.com/",
    "https://matrix.thehellings.com/_matrix/client/versions",
    "https://immich.thehellings.com/",
    "https://next.thehellings.com/status.php",
]
LAN_SITES = [
    "http://grafana.thehellings.lan/api/health",
    "http://jellyfin.thehellings.lan/health",
    "http://kuma.thehellings.lan/",
    "http://matrix.k3s.thehellings.lan/_matrix/client/versions",
]


def static(job, hosts, port, **extra):
    """One job, one target per host; instance label = short hostname."""
    j = {
        "job_name": job,
        "static_configs": [{"targets": [f"{h}{N}:{port}" for h in hosts]}],
        "relabel_configs": [{
            "source_labels": ["__address__"],
            "regex": r"([^.]+)\..*",
            "target_label": "instance",
        }],
    }
    j.update(extra)
    return j


def probe(job, module, targets, exporter="blackbox-exporter.monitoring.svc:9115",
          path="/probe", labels=None, interval=None):
    sc = []
    if isinstance(targets, dict):
        for t, name in targets.items():
            sc.append({"targets": [t], "labels": {"name": name, **(labels or {})}})
    else:
        sc.append({"targets": list(targets), **({"labels": labels} if labels else {})})
    j = {
        "job_name": job,
        "metrics_path": path,
        "params": {"module": [module]},
        "static_configs": sc,
        "relabel_configs": [
            {"source_labels": ["__address__"], "target_label": "__param_target"},
            {"source_labels": ["__param_target"], "target_label": "instance"},
            {"target_label": "__address__", "replacement": exporter},
        ],
    }
    if interval:
        j["scrape_interval"] = interval
        j["scrape_timeout"] = "30s"
    return j


SA = "/var/run/secrets/kubernetes.io/serviceaccount"
k8s_tls = {"ca_file": f"{SA}/ca.crt"}
k8s_auth = {"credentials_file": f"{SA}/token"}

jobs = [
    {"job_name": "prometheus", "static_configs": [{"targets": ["localhost:9090"]}]},
    {"job_name": "alertmanager",
     "static_configs": [{"targets": ["alertmanager.monitoring.svc:9093"]}]},
    {"job_name": "matrix-alertmanager-receiver",
     "static_configs": [{"targets": ["matrix-alertmanager-receiver.monitoring.svc:12345"]}]},

    # ---- NixOS host basics ------------------------------------------------
    static("node", NIXOS, 9100),
    static("systemd", NIXOS, 9558),
    static("ping", NIXOS, 9427),
    static("smartctl", PHYSICAL, 9633, scrape_interval="60s"),

    # ---- NixOS services ---------------------------------------------------
    static("nginx", NGINX, 9113),
    static("postgres", POSTGRES, 9187),
    static("mysql", MYSQL, 9104),
    static("bind", BIND, 9119),
    static("fail2ban", FAIL2BAN, 9191),
    static("haproxy", ["linode"], 8405),
    static("gitea", ["gitea"], 3000),
    static("immich", ["immich"], 8081),
    static("immich-microservices", ["immich"], 8082),
    static("grafana", ["hosea"], 3001),
    static("nixbot", ["jeremiah"], 8010),
    static("etcd", K3S, 2381),
    static("k3s-supervisor", K3S, 6443, scheme="https",
           tls_config={"insecure_skip_verify": True}, authorization=k8s_auth),

    # ---- Appliances -------------------------------------------------------
    # TrueNAS SCALE pushes graphite to hosea's graphite exporter
    static("truenas", ["hosea"], 9108, honor_labels=True),
    {
        "job_name": "restic_backups",
        "scheme": "https",
        "tls_config": {"insecure_skip_verify": True},
        "basic_auth": {
            "username_file": "/etc/prometheus/secrets/restic/username",
            "password_file": "/etc/prometheus/secrets/restic/password",
        },
        "static_configs": [{"targets": ["nas1.thehellings.lan:30248"],
                            "labels": {"instance": "nas1"}}],
    },
    {
        # One scrape per PVE cluster (any node answers for all of them)
        "job_name": "pve",
        "metrics_path": "/pve",
        "params": {"module": ["default"], "cluster": ["1"], "node": ["1"]},
        "scrape_interval": "60s",
        "scrape_timeout": "45s",
        "static_configs": [
            {"targets": ["pve2.thehellings.lan"], "labels": {"pve_cluster": "cluster1"}},
            {"targets": ["pve1.thehellings.lan"], "labels": {"pve_cluster": "pve1"}},
        ],
        "relabel_configs": [
            {"source_labels": ["__address__"], "target_label": "__param_target"},
            {"source_labels": ["__param_target"], "target_label": "instance"},
            {"target_label": "__address__", "replacement": "pve-exporter.monitoring.svc:9221"},
        ],
    },
    {
        "job_name": "snmp-arista",
        "metrics_path": "/snmp",
        "params": {"auth": ["arista_v3"], "module": ["system", "if_mib", "arista_sw", "hrDevice", "hrStorage"]},
        "scrape_interval": "60s",
        "scrape_timeout": "45s",
        "static_configs": [{"targets": ["10.42.0.5"], "labels": {"name": "arista"}}],
        "relabel_configs": [
            {"source_labels": ["__address__"], "target_label": "__param_target"},
            {"source_labels": ["__param_target"], "target_label": "instance"},
            {"target_label": "__address__", "replacement": "snmp-exporter.monitoring.svc:9116"},
        ],
    },
    {
        "job_name": "snmp-printer",
        "metrics_path": "/snmp",
        "params": {"auth": ["public_v2"], "module": ["system", "printer_mib"]},
        "scrape_interval": "5m",
        "scrape_timeout": "60s",
        "static_configs": [{"targets": ["10.42.1.3"], "labels": {"name": "printer"}}],
        "relabel_configs": [
            {"source_labels": ["__address__"], "target_label": "__param_target"},
            {"source_labels": ["__param_target"], "target_label": "instance"},
            {"target_label": "__address__", "replacement": "snmp-exporter.monitoring.svc:9116"},
        ],
    },
    {"job_name": "unifi", "scrape_interval": "30s",
     "static_configs": [{"targets": ["unpoller.monitoring.svc:9130"]}]},

    # ---- Blackbox probes --------------------------------------------------
    probe("icmp", "icmp", INFRA),
    probe("http-appliances", "http_any", HTTP_APPLIANCES),
    probe("http-public", "http_2xx", PUBLIC_SITES, labels={"scope": "public"}),
    probe("http-lan", "http_2xx", LAN_SITES, labels={"scope": "lan"}),
    probe("tls-certs", "tls_cert", ["thehellings.com:443", "src.thehellings.com:443",
                                     "matrix.thehellings.com:443", "immich.thehellings.com:443",
                                     "next.thehellings.com:443"], interval="5m"),
    probe("dns", "dns_lan", ["10.42.1.5:53"], labels={"name": "genesis-bind"}),

    # ---- Kubernetes -------------------------------------------------------
    {"job_name": "kube-state-metrics", "honor_labels": True,
     "static_configs": [{"targets": ["kube-state-metrics.monitoring.svc:8080"]}]},
    {
        "job_name": "kubelet",
        "scheme": "https",
        "kubernetes_sd_configs": [{"role": "node"}],
        "tls_config": {**k8s_tls, "insecure_skip_verify": True},
        "authorization": k8s_auth,
        "relabel_configs": [{"source_labels": ["__meta_kubernetes_node_name"], "target_label": "node"}],
    },
    {
        "job_name": "cadvisor",
        "scheme": "https",
        "metrics_path": "/metrics/cadvisor",
        "kubernetes_sd_configs": [{"role": "node"}],
        "tls_config": {**k8s_tls, "insecure_skip_verify": True},
        "authorization": k8s_auth,
        "relabel_configs": [{"source_labels": ["__meta_kubernetes_node_name"], "target_label": "node"}],
        "metric_relabel_configs": [
            # drop the high-cardinality, rarely used series
            {"source_labels": ["__name__"], "action": "drop",
             "regex": "container_(tasks_state|memory_failures_total|blkio_device_usage_total)"},
        ],
    },
    {
        "job_name": "apiserver",
        "scheme": "https",
        "kubernetes_sd_configs": [{"role": "endpointslice"}],
        "tls_config": {**k8s_tls, "insecure_skip_verify": True},
        "authorization": k8s_auth,
        "relabel_configs": [{
            "source_labels": ["__meta_kubernetes_namespace", "__meta_kubernetes_service_name",
                              "__meta_kubernetes_endpointslice_port_name"],
            "action": "keep", "regex": "default;kubernetes;https",
        }],
        "metric_relabel_configs": [
            {"source_labels": ["__name__"], "action": "drop",
             "regex": "apiserver_(request_body_size_bytes|response_sizes|watch_events_sizes|request_sli_duration_seconds)_bucket|etcd_request_duration_seconds_bucket"},
        ],
    },
    {
        # Any pod that declares a container port named "metrics" (coredns,
        # traefik, longhorn-manager, cnpg, ...). Opt out with annotation
        # prometheus.io/scrape: "false".
        "job_name": "k8s-pods",
        "kubernetes_sd_configs": [{"role": "pod"}],
        "relabel_configs": [
            {"source_labels": ["__meta_kubernetes_pod_container_port_name"], "action": "keep", "regex": "metrics"},
            {"source_labels": ["__meta_kubernetes_pod_annotation_prometheus_io_scrape"], "action": "drop", "regex": "false"},
            {"source_labels": ["__meta_kubernetes_pod_phase"], "action": "drop", "regex": "Succeeded|Failed"},
            {"source_labels": ["__meta_kubernetes_pod_annotation_prometheus_io_path"], "action": "replace",
             "regex": "(.+)", "target_label": "__metrics_path__"},
            {"source_labels": ["__meta_kubernetes_namespace"], "target_label": "namespace"},
            {"source_labels": ["__meta_kubernetes_pod_name"], "target_label": "pod"},
            {"source_labels": ["__meta_kubernetes_pod_container_name"], "target_label": "container"},
            {"source_labels": ["__meta_kubernetes_pod_label_app_kubernetes_io_name",
                               "__meta_kubernetes_pod_label_app", "__meta_kubernetes_pod_container_name"],
             "separator": ";", "regex": "^;*([^;]+).*", "target_label": "job"},
        ],
    },
    {
        # Pods that opt in by annotation (for ports not named "metrics")
        "job_name": "k8s-annotated-pods",
        "kubernetes_sd_configs": [{"role": "pod"}],
        "relabel_configs": [
            {"source_labels": ["__meta_kubernetes_pod_annotation_prometheus_io_scrape"], "action": "keep", "regex": "true"},
            {"source_labels": ["__meta_kubernetes_pod_annotation_prometheus_io_port"], "action": "keep", "regex": ".+"},
            {"source_labels": ["__address__", "__meta_kubernetes_pod_annotation_prometheus_io_port"],
             "regex": r"([^:]+)(?::\d+)?;(\d+)", "replacement": "$1:$2", "target_label": "__address__"},
            {"source_labels": ["__meta_kubernetes_pod_annotation_prometheus_io_path"], "action": "replace",
             "regex": "(.+)", "target_label": "__metrics_path__"},
            {"source_labels": ["__meta_kubernetes_namespace"], "target_label": "namespace"},
            {"source_labels": ["__meta_kubernetes_pod_name"], "target_label": "pod"},
            {"source_labels": ["__meta_kubernetes_pod_container_name"], "target_label": "job"},
        ],
    },
]

config = {
    "global": {
        "scrape_interval": "30s",
        "scrape_timeout": "10s",
        "evaluation_interval": "30s",
        "external_labels": {"cluster": "homelab"},
    },
    "alerting": {"alertmanagers": [{"static_configs": [{"targets": ["alertmanager.monitoring.svc:9093"]}]}]},
    "rule_files": ["/etc/prometheus/rules/*.yml"],
    "scrape_configs": jobs,
}

body = json.dumps(config, indent=2)
out = (
    "# GENERATED by gen-config.py -- edit that file and re-run it, do not edit by hand.\n"
    "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: prometheus-config\ndata:\n"
    "  prometheus.yml: |\n" + "\n".join("    " + l for l in body.splitlines()) + "\n"
)
(HERE / "config.yaml").write_text(out)
print(f"wrote config.yaml with {len(jobs)} jobs")
