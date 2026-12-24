{ lib, ... }:

# Keep farm builds from taking jeremiah down with them.
#
# jeremiah is a farm builder, the farm scheduler/balancer, an etcd member, a
# Longhorn node and the Hindsight LLM host, and it has no swap. On 2026-12-24
# two large parallel builds (cores = 0, so each derivation ran -j48: 48
# cc1plus at ~0.55 GB each) exhausted RAM. The global OOM killer then took
# longhorn-manager (a BestEffort pod, oom_score_adj 1000) instead of the
# compilers, and sshd, nebula and node-exporter stopped answering for minutes.
#
# nix-grpc-daemon proxies to the local nix-daemon socket, so every farm build
# on this host runs inside nix-daemon.service; limits there cover them all.
{
  # Per-derivation parallelism (NIX_BUILD_CORES, make/cargo -j). The shared
  # module sets 0 (= all 48 threads) without mkDefault, hence mkForce.
  nix.settings.cores = lib.mkForce 12;

  systemd.services = {
    nix-daemon.serviceConfig = {
      # Percentages of physical RAM, so the limit grows with the planned
      # memory upgrade without another change: ~22/25 GB of today's 62 GB,
      # ~45/51 GB at 128 GB. Past MemoryHigh the kernel reclaims and
      # throttles the builds; at MemoryMax the OOM kill stays inside this
      # cgroup and the rest of the host is untouched.
      MemoryHigh = "35%";
      MemoryMax = "40%";
      # If a global OOM still happens, make build processes (which inherit
      # this) at least as killable as BestEffort pods; among equal scores the
      # kernel picks the largest, which is a compiler, not longhorn-manager.
      OOMScoreAdjust = 1000;
      # The systemd default (stop) would tear down the whole daemon, and
      # every other running build, when one compiler is OOM-killed.
      OOMPolicy = "continue";
    };

    # Keep the host reachable during memory pressure. The kubelet already
    # sets its own and its pods' scores, so k3s is left alone.
    sshd.serviceConfig.OOMScoreAdjust = -900;
    "nebula@nebula.thehellings.com".serviceConfig.OOMScoreAdjust = -900;
  };
}
