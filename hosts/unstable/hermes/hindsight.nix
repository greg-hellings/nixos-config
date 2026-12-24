{
  config,
  lib,
  pkgs,
  ...
}:

# Hindsight (https://github.com/vectorize-io/hindsight) as the external
# memory provider for the emily and applicator profiles, one bank each (see
# hindsightProfiles). Hermes keeps its built-in MEMORY.md/USER.md (small,
# always in the prompt). Hindsight adds a long-term
# bank: it recalls relevant facts before each turn, retains conversations, and
# exposes hindsight_recall/retain/reflect tools.
#
# Pieces:
#   - Server: the upstream image, pinned by digest, under podman. API on
#     127.0.0.1:8888, control-plane UI on 127.0.0.1:9999 (browse memories
#     with `ssh -L 9999:127.0.0.1:9999 hermes`).
#   - Models, all on the LAN, no cloud API:
#     - LLM (fact extraction, consolidation, reflect): Qwen4-35B-A3B on
#       llama.cpp on jeremiah (hosts/unstable/jeremiah/llama-cpp.nix), via
#       the keyless OpenAI-compatible `lmstudio` provider.
#     - Embeddings (hs-embed-1) and reranker (hs-rerank-1): TEI in k3s
#       (manifests/hindsight). They can't run in-process here: pve3 has no
#       AVX and torch dies with SIGILL in the reranker on real-size batches.
#       Knowledge banks reuse the same embedder (KB provider `text`) instead
#       of loading EmbeddingGemma locally.
#   - Storage: PostgreSQL 18 + pgvector through greg.databases (which also
#     gives a nightly postgresqlBackup dump).
#   - Plugin: the hermes provider at the commit Nous pins in
#     plugin-catalog/hindsight.yaml, linked into the emily profile. Its Python
#     deps (hindsight-client, hindsight-embed) go into the sealed venv through
#     extraPythonPackages. Their own deps (aiohttp, pydantic, rich, ...) are
#     already in the venv, so they're built without propagated deps; the
#     module's collision check rejects anything that shadows the venv.
#
# Turning it on for the profile is runtime state, not Nix: emily's
# config.yaml is the migrated mutable file, so set `memory.provider:
# hindsight` there after this deploys. Setting it before the plugin exists
# makes Hermes try to install the provider from its catalog into the sealed
# venv.
let
  cfg = config.services.hermes-agent;
  hermesHome = "${cfg.stateDir}/.hermes";

  apiPort = 8888;
  uiPort = 9999;

  # Commit pinned by NousResearch/hermes-agent plugin-catalog/hindsight.yaml
  # (integrations/hermes/v2.0.0).
  pluginSrc = pkgs.fetchFromGitHub {
    owner = "vectorize-io";
    repo = "hindsight";
    rev = "0aca9f80ec87237756c445ac27bf9e5affdc67fe";
    hash = "sha256-7eG12P7synJxuxZ4Dg/resCmoM+mLFcGiKjnOwOuCYQ=";
  };

  # Client libraries from the same release as the server image.
  version = "1.4.0";
  libSrc = pkgs.fetchFromGitHub {
    owner = "vectorize-io";
    repo = "hindsight";
    rev = "v${version}";
    hash = "sha256-9HvIxEW4sOxxXNaXwehVSYv4S/gj25ZMF9L0X4P+hFs=";
  };

  # The provider directory. Hermes names a memory provider after its
  # directory, so the link below must be called `hindsight`.
  plugin = pkgs.runCommand "hermes-plugin-hindsight" { } ''
    cp -r --no-preserve=mode ${pluginSrc}/hindsight-integrations/hermes $out
    rm -rf $out/tests
  '';

  # Profiles that use Hindsight, each with its own bank. Banks are fully
  # isolated: a profile only sees another bank if its config.json lists it
  # in recall_additional_banks.
  hindsightProfiles = [
    "emily"
    "applicator"
  ];

  # Read by the plugin from the active profile's HERMES_HOME.
  pluginConfig =
    bank:
    builtins.toJSON {
      mode = "local_external";
      api_url = "http://127.0.0.1:${toString apiPort}";
      bank_id = bank;
      memory_mode = "hybrid";
      # Keep "💭 Hindsight ..." status lines out of the Matrix rooms.
      recall_indicator = false;
      retain_indicator = false;
      # Recall ranks rather than judges; drop the unrelated tail.
      recall_min_scores = {
        reranker = 0.25;
      };
    };

  py = cfg.package.python.pkgs;
  mkHindsightLib =
    pname: subdir:
    py.buildPythonPackage {
      inherit pname version;
      pyproject = true;
      src = "${libSrc}/${subdir}";
      build-system = [ py.hatchling ];
      # Runtime deps come from the hermes venv (see the header).
      dependencies = [ ];
      dontCheckRuntimeDeps = true;
      doCheck = false;
    };
in
{
  services = {
    hermes-agent.extraPythonPackages = [
      (mkHindsightLib "hindsight-client" "hindsight-clients/python")
      (mkHindsightLib "hindsight-embed" "hindsight-embed")
    ];

    hermes-agent.hermesHomeFiles = lib.listToAttrs (
      map (p: lib.nameValuePair "profiles/${p}/hindsight/config.json" (pluginConfig p)) hindsightProfiles
    );

    postgresql = {
      package = pkgs.postgresql_18;
      extensions = ps: [ ps.pgvector ];
      # Only the container on loopback, only this db/role.
      authentication = lib.mkBefore ''
        host hindsight hindsight 127.0.0.1/32 trust
      '';
      # greg.databases logs every statement; here that would copy the whole
      # memory bank into postgresql.log.
      settings.log_statement = lib.mkForce "ddl";
    };
  };

  greg.databases.hindsight = { };

  virtualisation = {
    # pve3 has no overlay module loaded (not in /proc/filesystems here) and an
    # unprivileged CT can't load it, so podman's default overlay driver
    # would fail. vfs works anywhere, but every layer is a full copy of the
    # rootfs so far: the first pull of the full 2 GB image wrote >11 GB and
    # held the colmena switch for 10+ minutes.
    containers.storage.settings.storage.driver = "vfs";

    oci-containers = {
      backend = "podman";
      containers.hindsight = {
        # -slim: same server and UI, without torch and the bundled local
        # models (0.6 GB vs 2.05 GB compressed). Embeddings and reranking run
        # on TEI in k3s and torch can't run on this no-AVX CPU anyway.
        image = "ghcr.io/vectorize-io/hindsight:${version}-slim@sha256:3814ed62378220d3371bdcaa878aec5a4838e36a8076ca728c60ad89cd9f20f3";
        # Host networking: reach postgres on loopback and bind the API/UI to
        # loopback only. The firewall stays closed for both.
        extraOptions = [ "--network=host" ];
        environment = {
          HINDSIGHT_API_HOST = "127.0.0.1";
          HINDSIGHT_API_PORT = toString apiPort;
          HINDSIGHT_API_DATABASE_URL = "postgresql://hindsight@127.0.0.1:5432/hindsight";
          HINDSIGHT_API_LLM_PROVIDER = "lmstudio";
          HINDSIGHT_API_LLM_BASE_URL = "http://jeremiah.thehellings.lan:8091/v1";
          HINDSIGHT_API_LLM_MODEL = "qwen4-35b-a3b";
          # llama-server has 2 slots and runs on CPU+GPU: don't queue 32
          # requests against 120 s timeouts.
          HINDSIGHT_API_LLM_MAX_CONCURRENT = "2";
          HINDSIGHT_API_LLM_TIMEOUT = "600";
          HINDSIGHT_API_REFLECT_LLM_TIMEOUT = "300";
          HINDSIGHT_API_EMBEDDINGS_PROVIDER = "tei";
          HINDSIGHT_API_EMBEDDINGS_TEI_URL = "http://hindsight-embed.k3s.thehellings.lan";
          HINDSIGHT_API_RERANKER_PROVIDER = "tei";
          HINDSIGHT_API_RERANKER_TEI_URL = "http://hindsight-rerank.k3s.thehellings.lan";
          HINDSIGHT_API_KB_EMBEDDINGS_PROVIDER = "text";
          HINDSIGHT_ENABLE_CP = "true";
          HINDSIGHT_CP_HOSTNAME = "localhost";
          HINDSIGHT_CP_PORT = toString uiPort;
        };
      };
    };
  };

  systemd = {
    services = {
      # The migrations run `CREATE EXTENSION vector`, which needs a superuser.
      hindsight-db-setup = {
        description = "Create the pgvector extension in the hindsight database";
        # The hindsight database comes from ensureDatabases, which runs in
        # postgresql-setup.service, not postgresql.service. Ordering only
        # after the server raced it: psql exited 2 (no such database).
        after = [ "postgresql-setup.service" ];
        requires = [ "postgresql-setup.service" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          User = "postgres";
        };
        script = ''
          ${config.services.postgresql.package}/bin/psql -d hindsight -v ON_ERROR_STOP=1 \
            -c 'CREATE EXTENSION IF NOT EXISTS vector'
        '';
      };

      podman-hindsight = {
        after = [ "hindsight-db-setup.service" ];
        requires = [ "hindsight-db-setup.service" ];
      };
    };

    tmpfiles.rules = lib.concatMap (p: [
      "d ${hermesHome}/profiles/${p}/plugins 0750 ${cfg.user} ${cfg.group} - -"
      "L+ ${hermesHome}/profiles/${p}/plugins/hindsight - - - - ${plugin}"
    ]) hindsightProfiles;
  };
}
