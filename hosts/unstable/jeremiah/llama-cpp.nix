{
  pkgs,
  ...
}:

# Local LLM for Hindsight (emily's long-term memory on the hermes CT): fact
# extraction on retain, consolidation, reflect. OpenAI-compatible API at
# http://jeremiah.thehellings.lan:8091/v1, LAN (br0) only.
#
# Model: Qwen4-35B-A3B, a MoE with ~3-4B active parameters per token, so it
# runs at usable speed on CPU. On Hindsight's own all-operations leaderboard it
# scores 87.6 alone (90.3 with hs-decide-1-flash), above claude-haiku-5.5
# (85.5). ggml-org's Q4_K_M keeps the ~20B per-layer n-gram table on disk and
# reads it lazily, so it isn't resident in RAM.
#
# Placement: the GPU (Navi10, Vulkan) takes attention and the dense weights,
# which is what makes long-prompt processing fast; the routed experts stay in
# system RAM (--cpu-moe). jeremiah is also an etcd member and the build-farm
# scheduler, so the unit runs at low CPU/IO weight and with a memory ceiling:
# under contention, builds and k3s win.
#
# First start downloads the GGUF (~33 GB) from Hugging Face into
# /var/cache/llama-cpp; until that finishes the port isn't listening.
let
  port = 8091;
in
{
  services.llama-cpp = {
    enable = true;
    package = pkgs.llama-cpp.override { vulkanSupport = true; };
    settings = {
      host = "0.0.0.0";
      inherit port;
      hf-repo = "ggml-org/Qwen4-35B-A3B-GGUF:Q4_K_M";
      alias = "qwen4-35b-a3b";
      # Two slots of 64k each: Hindsight retains can run concurrently and a
      # single reflect/consolidation prompt has been seen near 50k tokens.
      ctx-size = 131072;
      parallel = 2;
      n-gpu-layers = 999;
      cpu-moe = true;
      flash-attn = "on";
      jinja = true;
      # Physical cores; SMT siblings don't help a bandwidth-bound decode.
      threads = 24;
      metrics = true;
    };
  };

  systemd.services.llama-cpp.serviceConfig = {
    # DynamicUser needs these for /dev/dri/renderD128 (Vulkan).
    SupplementaryGroups = [
      "render"
      "video"
    ];
    CPUWeight = 20;
    IOWeight = 20;
    Nice = 10;
    MemoryHigh = "40G";
    MemoryMax = "46G";
  };

  networking.firewall.interfaces.br0.allowedTCPPorts = [ port ];
}
