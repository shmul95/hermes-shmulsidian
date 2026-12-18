# GENERATED from fixtures/hosts/hermes.nix (hosts 141003c3d00d) by deleting the blocks that moved into
# nixosModules.container (see 14-HERMES-SPLIT.md). What remains is what hosts keeps.
# nixos/hermes.nix — Hermes Agent ("creature") for MemTide
#
# Runs hermes-agent in container mode with:
# - hermes-shmulsidian memory plugin (vault search/read/create)
# - memtide-dev workspace mounted (vault is nested inside at repos/memtide-vault)
# - Discord bot integration (@creature)
# - agenix secrets for API keys
#
# Secrets needed (in creature-env.age):
#   XIAOMI_API_KEY       - MiMo model provider
#   DISCORD_BOT_TOKEN    - Discord bot
#   GATEWAY_ALLOW_ALL_USERS=true
{ inputs, config, lib, pkgs, username, ... }: let
  system = pkgs.stdenv.hostPlatform.system;
  hermesPkg = inputs.hermes-agent.packages.${system}.default;

  # Workspace is mounted read-only for project context (CLAUDE.md, repos/).
  workspaceMount = "/data/memtide-dev";
  # The vault is overlaid read-write on top of the workspace's nested copy, so
  # absolute paths under the workspace keep working. Host side is configurable
  # via the literal hostVaultPath below (was flake.cabanashmul.nixos.vaultPath).
  vaultMount = "${workspaceMount}/repos/memtide-vault";
  hostVaultPath = "/home/shmul95/Repositories/memtide-dev/repos/memtide-vault";

  # hermes-agent module defaults to user="hermes" and stateDir="/var/lib/hermes"
  stateDir = "/var/lib/hermes";
    # Git-over-SSH from inside the container: agenix secrets are mounted at
    # ~/.ssh/agenix, and this maps the two GitHub identities to their keys.
    hermesSshConfig = pkgs.writeText "ssh-config" ''
      Host github.com
        HostName github.com
        User git
        IdentityFile ~/.ssh/agenix/github-personal
        IdentitiesOnly yes

      Host github-work.com
        HostName github.com
        User git
        IdentityFile ~/.ssh/agenix/github-work
        IdentitiesOnly yes
    '';

    creatureWrapper = pkgs.writeShellScriptBin "creature" ''
      export HERMES_HOME="${stateDir}/.hermes"
      export HOME="${stateDir}"
      exec ${hermesPkg}/bin/hermes "$@"
    '';

    # glibc address-sorting config: prefer IPv4.
    # AAAA lookups on this network are poisoned (discord.gg resolves to
    # Facebook's face:b00c block) and aiohttp prefers IPv6, so the gateway
    # connect times out and the liveness probe kills the adapter. The container
    # uses the host network namespace, so net.* sysctls are refused by runc and
    # --dns is ignored — sorting IPv4 first is the one lever that still works
    # container-side.
    gaiConf = pkgs.writeText "gai.conf" ''
      precedence ::ffff:0:0/96  100
    '';

    # GitHub CLI init wrapper — runs before the main entrypoint
    githubInitScript = pkgs.writeShellScript "init-github.sh" ''
      # Source environment file if mounted
      if [ -f /data/.env.secrets ]; then
        set -a
        source /data/.env.secrets
        set +a
      fi

      # Ensure PATH includes standard locations
      export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

      # Install GitHub CLI if not present
      if ! command -v gh >/dev/null 2>&1; then
        echo "Installing GitHub CLI..."
        if command -v apt-get >/dev/null 2>&1; then
          # Use direct download instead of apt repository to avoid GPG issues
          GH_VERSION=$(curl -sL https://api.github.com/repos/cli/cli/releases/latest | grep '"tag_name"' | sed -E 's/.*"v([^"]+)".*/\1/')
          if [ -n "$GH_VERSION" ]; then
            curl -sL "https://github.com/cli/cli/releases/download/v''${GH_VERSION}/gh_''${GH_VERSION}_linux_amd64.tar.gz" \
              | tar xz -C /tmp
            mv /tmp/gh_''${GH_VERSION}_linux_amd64/bin/gh /usr/local/bin/
            rm -rf /tmp/gh_''${GH_VERSION}_linux_amd64
            echo "GitHub CLI v$GH_VERSION installed"
          else
            echo "Failed to get GitHub CLI version, trying apt..."
            apt-get update -qq 2>/dev/null || true
            apt-get install -y -qq gh 2>/dev/null || true
          fi
        fi
      fi

      # Install git if not present
      if ! command -v git >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
        apt-get install -y -qq git 2>/dev/null || true
      fi

      # Retire the hand-patched shmulsidian plugin. It lived at
      # plugins/shmulsidian-local (with plugins/shmulsidian symlinked to it)
      # and carried a deploy-time venv bootstrap that has since drifted. The
      # plugin now ships from extraPlugins and finds its own venv, so the old
      # copy is just a duplicate that would register a second "shmulsidian"
      # memory provider. Drop it once the nix-managed one is in place.
      if [ -d /data/.hermes/plugins/nix-managed-shmulsidian ] && [ -e /data/.hermes/plugins/shmulsidian-local ]; then
        rm -f /data/.hermes/plugins/shmulsidian
        rm -rf /data/.hermes/plugins/shmulsidian-local
      fi

      # Run the original entrypoint
      exec /data/current-entrypoint "$@"
    '';
in {
    # Agenix secrets
    age.secrets.creature-env = {
      file = "${inputs.secrets}/creature-env.age";
      owner = "hermes";
      group = "hermes";
      mode = "0440";
    };

    # Host user access
    users.users.${username}.extraGroups = [ "hermes" ];

    # Write gh credentials on every rebuild (reads GITHUB_TOKEN from .env)
    system.activationScripts."hermes-gh-auth" = lib.stringAfter [ "hermes-agent-setup" ] ''
      ENV_FILE="${stateDir}/.hermes/.env"
      GH_CONFIG="${stateDir}/home/.config/gh"
      if [ -f "$ENV_FILE" ]; then
        GITHUB_TOKEN=$(grep '^GITHUB_TOKEN=' "$ENV_FILE" | cut -d= -f2- | tr -d '"' | tr -d "'")
        if [ -n "$GITHUB_TOKEN" ]; then
          mkdir -p "$GH_CONFIG"
          cat > "$GH_CONFIG/hosts.yml" <<GH_AUTH_EOF
github.com:
    oauth_token: $GITHUB_TOKEN
    user: shmul95
    git_protocol: https
GH_AUTH_EOF
          chown -R ${config.services.hermes-agent.user}:${config.services.hermes-agent.group} "${stateDir}/home/.config"
          chmod 0600 "$GH_CONFIG/hosts.yml"
          echo "hermes-gh-auth: credentials updated"
        fi
      fi
    '';

    # creature CLI in PATH
    environment.systemPackages = [ creatureWrapper ];

    services.hermes-agent = {
      enable = true;
      addToSystemPackages = true;

      # Secrets
      environmentFiles = [
        config.age.secrets.creature-env.path
      ];

      # Env vars for the shmulsidian plugin and the research cron job are NOT
      # set via `environment` — in container mode the upstream pre-start only
      # forwards HERMES_UID/GID/HOME/MANAGED/MESSAGING_CWD into `docker create`.
      # Everything else must ride along as `--env=` flags in extraOptions below.

      # Declarative config
      settings = {
        model = {
          provider = "xiaomi";
          default = "mimo-v2.6-pro";
        };

        # Ordered fallbacks if the primary provider is unavailable.
        fallback_providers = [
          {
            provider = "openai-codex";
            default = "gpt-5.4-mini";
          }
          {
            provider = "deepseek";
            default = "deepseek-v4-pro";
          }
          {
            provider = "kimi-coding";
            default = "kimi-k2.6";
          }
        ];


        display = {
          interface = "tui";
          skin = "slate";
        };

        approvals.mode = "smart";
        agent = {
          tool_use_enforcement = true;
          api_timeout = 30;  # 30s instead of default 180s
        };

        # Discord - declarative
        discord = {
          enabled = true;
          thread_sessions_per_user = true;  # each thread gets its own session
          auto_thread = true;               # auto-create thread on @mention in channels
        };

        # Allow concurrent sessions across threads
        gateway = {
          max_concurrent_sessions = 10;
        };

      };

      # Container mode
      container = {
        hostUsers = [ username ];

        # Mount the whole workspace read-only, then overlay the vault read-write
        extraVolumes = [
          "/home/${username}/Repositories/memtide-dev:${workspaceMount}:ro"
          "${hostVaultPath}:${vaultMount}:rw"
          "${config.age.secrets.creature-env.path}:/data/.env.secrets:ro"
          # Git-over-SSH inside the container.
          "/run/agenix:/home/hermes/.ssh/agenix:ro"
          "${hermesSshConfig}:/home/hermes/.ssh/config:ro"
          # Host nix CLI (uses the read-only /nix/store mount).
          "/run/current-system/sw/bin/nix:/usr/local/bin/nix:ro"
        ];

        # Mount host CA certificates so SSL verification works
        # (container's apt-installed bundle goes stale after first boot).
        # Mounted to a separate path to avoid conflicting with apt's
        # ca-certificates package which tries to overwrite the file.
        extraOptions = [
          # DNS — the container's /etc/resolv.conf has been hand-edited in the
          # past, after which Docker stops syncing it from the host. Pin the
          # resolvers so name resolution survives that and any host resolver
          # change (10.64.0.1 is the current host resolver, confirmed live
          # 2026-11-20 after 10.15.255.236 went stale and both it and the
          # 1.1.1.1 fallback started failing — this network's DNS appears
          # hostile to public resolvers; stick to the host's own resolver).
          "--dns=10.64.0.1"
          # Prefer IPv4 in glibc address sorting (see gaiConf above).
          "--volume=${gaiConf}:/etc/gai.conf:ro"
          # Container env — the only channel that reaches `docker create`.
          # SHMULSIDIAN_VAULT_PATH makes the shmulsidian plugin use memtide-vault
          # explicitly instead of falling back to ~/shmulsidian.
          "--env=SHMULSIDIAN_VAULT_PATH=${vaultMount}"
          # Research digest delivery target. DISCORD_HOME_CHANNEL (the channel ID,
          # a Discord snowflake) is supplied via creature-env.age — it is
          # server-specific like the bot token. DISCORD_HOME_CHANNEL_NAME is the
          # display name shown in hermes delivery listings.
          "--env=DISCORD_HOME_CHANNEL_NAME=memtide-research"
          # Cron inactivity limit (seconds). Idle-time based — a busy research
          # run never trips it; it only fires if the job hangs silent.
          "--env=HERMES_CRON_TIMEOUT=1800"
          # GitHub CLI init wrapper
          "--volume=${githubInitScript}:/data/init-github.sh:ro"
          "--entrypoint=/data/init-github.sh"
        ];
      };
    };
}
