# nixosModules.container: the generic part of running Hermes Agent in container
# mode with the shmulsidian memory plugin and the free research backends.
# Moved verbatim from the host's hermes.nix (see 14-HERMES-SPLIT.md in the
# spine vault). Secrets, machine paths, model choice and Discord settings stay
# in the host.
#
# Requirements on the consumer (it imports them itself, like today):
#   - hermes-agent's NixOS module (provides services.hermes-agent)
#   - this flake's nixosModules.default (adds the shmulsidian plugin to
#     extraPlugins and provisions its venv); the module asserts it is present.
# Inert until services.hermes-shmulsidian.container.enable = true.
{ self }:
{ config, lib, pkgs, ... }:
let
  cfg = config.services.hermes-shmulsidian.container;
  system = pkgs.stdenv.hostPlatform.system;
  shmulsidianPlugin = self.packages.${system}.default;

    # Free web_extract backend. Every extract-capable provider bundled with
    # hermes (firecrawl, tavily, exa, parallel) is a paid API, and the free
    # search backends (ddgs, brave-free, searxng) are all search-only — so a
    # research job with no budget could find sources but never read them.
    # This plugin fetches with stdlib urllib and strips HTML with stdlib
    # html.parser. Deployed via extraPlugins below.
    localExtractPlugin = pkgs.runCommand "local-extract" {} ''
      mkdir -p "$out"
      cp ${./plugins/local-extract/plugin.yaml} "$out/plugin.yaml"
      cp ${./plugins/local-extract/__init__.py} "$out/__init__.py"
      cp ${./plugins/local-extract/provider.py} "$out/provider.py"
    '';

    # Knowledge-base writes land 0600 (mktemp) owned by whichever uid ran the
    # tool — uid 987 from the gateway, root when a cron run is triggered by
    # hand. The human owner of the vault then cannot read the note in Obsidian
    # or `git add` it. This post_tool_call hook widens vault writes to 0664
    # and, when privileged, hands ownership back to the vault owner.
    vaultPermsPlugin = pkgs.runCommand "vault-perms" {} ''
      mkdir -p "$out"
      cp ${./plugins/vault-perms/plugin.yaml} "$out/plugin.yaml"
      cp ${./plugins/vault-perms/__init__.py} "$out/__init__.py"
    '';
in {
  options.services.hermes-shmulsidian.container.enable =
    lib.mkEnableOption "the generic hermes container scaffolding (research plugins, web backends, python extras)";

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.elem shmulsidianPlugin config.services.hermes-agent.extraPlugins;
        message = "services.hermes-shmulsidian.container: the shmulsidian plugin is not in services.hermes-agent.extraPlugins; import hermes-shmulsidian.nixosModules.default as well.";
      }
    ];

    services.hermes-agent = {
      settings = {
        memory.provider = "shmulsidian";

        # Restrict cron jobs to research toolsets. This is the global gate for
        # every cron job (per-job `enabled_toolsets` can narrow it further).
        # - web / x_search — landscape research
        # - skills — research/arxiv, research/llm-wiki, research/blogwatcher, research/polymarket
        # - file — read the watchlist roster
        # - memory — shmulsidian search/read/create/list for the knowledge base
        platform_toolsets = {
          cron = [ "web" "x_search" "skills" "file" "memory" ];
        };

        # Web research backends — both free, no API key.
        #  - search  : ddgs (DuckDuckGo). Package pulled in via
        #              extraPythonPackages below; the plugin is bundled and
        #              auto-loads, it just needs the `ddgs` module importable.
        #  - extract : local-extract (hermes-plugins/local-extract). Without
        #              this the research job can only see search snippets —
        #              no free bundled backend can open a URL.
        web = {
          search_backend = "ddgs";
          extract_backend = "local-extract";
        };

        # User plugins are opt-in, unlike bundled backends which auto-load.
        # `local-extract` is installed into ~/.hermes/plugins/ by
        # extraPlugins below and has to be allow-listed here to run.
        plugins = {
          enabled = [ "local-extract" "vault-perms" ];
        };
      };

      # Order contract: local-extract, vault-perms, then shmulsidian (added by
      # nixosModules.default at the default order). mkBefore keeps this
      # order without the host needing mkForce.
      extraPlugins = lib.mkBefore [ localExtractPlugin vaultPermsPlugin ];

      # `ddgs` powers the free web.search_backend. It is an optional dep of
      # the bundled web/ddgs plugin: the plugin auto-registers either way,
      # but is_available() only turns true once this module imports.
      #
      # click is stripped: it is imported only by ddgs/cli.py (the `ddgs`
      # console entry point) and never on the DDGS library path, while
      # hermes's sealed venv already ships click — the build's collision
      # check hard-fails on any extraPythonPackages dist-info that shadows
      # a sealed one. lxml and primp are genuinely needed by the library
      # and are not in the sealed venv.
      extraPythonPackages = [
        # Discord adapter. hermes-agent ships the adapter code
        # (plugins/platforms/discord/) but not its `messaging` extra, so a
        # fresh container logs "Platform 'Discord' requirements not met" and
        # the gateway comes up with no adapter at all. Plain discord.py is
        # enough — this bot only posts text digests, no voice.
        #
        # aiohttp is stripped exactly like click on ddgs below: discord.py
        # needs it, but the sealed venv already ships it and the collision
        # check hard-fails on any extraPythonPackages dist-info that shadows
        # a sealed one. pythonRemoveDeps rewrites the wheel METADATA — a sed
        # on pyproject.toml does not, and the runtime-deps check still sees
        # the declaration and fails the build.
        (pkgs.python312Packages.discordpy.overridePythonAttrs (old: {
          # Propagate nothing. Every runtime dep discord.py needs (aiohttp and
          # its tree) is already in the sealed venv, and each one that leaks
          # through trips the collision check — first aiohttp, then cffi.
          dependencies = [];
          propagatedBuildInputs = [];
          nativeBuildInputs = (old.nativeBuildInputs or []) ++ [
            pkgs.python312Packages.pythonRelaxDepsHook
            # Build-time only: discord.py imports aiohttp while building its
            # wheel, but it must not propagate — the sealed venv has its own
            # and the collision check would reject the shadowing dist-info.
            pkgs.python312Packages.aiohttp
          ];
          pythonRemoveDeps = [ "aiohttp" ];
          dontCheck = true;
          doCheck = false;
          pytestCheckPhase = "";
        }))
        (pkgs.python312Packages.ddgs.overridePythonAttrs (old: {
          dependencies = pkgs.lib.filter (d: (d.pname or d.name or "") != "click") (
            old.dependencies or []
          );
          propagatedBuildInputs = pkgs.lib.filter (d: (d.pname or d.name or "") != "click") (
            old.propagatedBuildInputs or []
          );
          # Drop the runtime-deps check too: the wheel METADATA still lists
          # click (it is genuinely a dep of ddgs/cli.py), so the check would
          # reject a build that intentionally omits it. We want it omitted.
          nativeBuildInputs = pkgs.lib.filter (
            d:
              let n = d.pname or d.name or "";
              in n != "click" && n != "python-runtime-deps-check-hook.sh"
          ) (old.nativeBuildInputs or []);
          # Belt and braces: strip the click requirement from the declared
          # deps so nothing downstream re-introduces it.
          postPatch = (old.postPatch or "") + ''
            if [ -f pyproject.toml ]; then
              sed -i '/click/d' pyproject.toml
            fi
          '';
          dontCheck = true;
          doCheck = false;
          pytestCheckPhase = "";
        }))
      ];

      container = {
        enable = true;

        # Host CA certificates so SSL verification works (no host data here).
        extraOptions = lib.mkBefore [
          "--volume=/etc/ssl/certs/ca-certificates.crt:/etc/ssl/certs-host/ca-certificates.crt:ro"
          "--env=SSL_CERT_FILE=/etc/ssl/certs-host/ca-certificates.crt"
        ];
      };
    };
  };
}
