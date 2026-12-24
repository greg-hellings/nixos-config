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
# system RAM (--cpu-moe) and are streamed to the GPU for large batches. jeremiah is also an etcd member and the build-farm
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
      # Two slots sharing one 64k KV pool: Hindsight retains run
      # concurrently, and with a unified pool a single long reflect or
      # consolidation prompt can still use most of the 64k. Halved from 128k
      # to leave VRAM for the larger ubatch below (the card was at 7.4/8 GB).
      ctx-size = 65536;
      kv-unified = true;
      parallel = 2;
      n-gpu-layers = 999;
      cpu-moe = true;
      # Prompt processing (about half of each Hindsight call: 3.5-4.5k
      # prompt tokens at 77-95 tok/s) streams the CPU-resident experts to
      # the GPU once per ubatch. A 2048-token ubatch cuts a 4.5k-token
      # prompt from 9 transfers to 3.
      ubatch-size = 2048;
      # The default (mmap) leaves the experts in the page cache, which the
      # GPU can only copy from via a staging buffer. Loading them into
      # regular memory lets llama.cpp use pinned host buffers, as its own
      # startup warning suggests ("tensor overrides to CPU are used with
      # mmap enabled - consider using --load-mode none"). The cost is
      # rereading ~33 GB from NVMe on every restart.
      load-mode = "none";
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
