# nixos/hermes-general.nix — General-purpose Hermes Agent
#
# Runs hermes-agent directly on the host as a personal coding assistant
# (like Claude Code). No container, no Discord, no project-specific plugins.
# Runs as the host user (no dedicated system user).
#
# Secrets needed (in grok-api-key.age):
#   GROK_API_KEY - Grok model provider
{ inputs, config, lib, pkgs, username, ... }: let
  system = pkgs.stdenv.hostPlatform.system;
  hermesPkg = inputs.hermes-agent.packages.${system}.default;

  stateDir = "/home/${username}/.local/state/hermes";
    hermesWrapper = pkgs.writeShellScriptBin "hermes" ''
      export HERMES_HOME="${stateDir}/.hermes"
      export HOME="${stateDir}"
      exec ${hermesPkg}/bin/hermes "$@"
    '';
in {
    # Agenix secrets
    age.secrets.grok-api-key = {
      file = "${inputs.secrets}/grok-api-key.age";
      owner = username;
      mode = "0440";
    };

    # hermes CLI in PATH
    environment.systemPackages = [ hermesWrapper ];

    # Directory provisioning
    systemd.tmpfiles.rules = [
      "d ${stateDir}                2770 ${username} users - -"
      "d ${stateDir}/.hermes        2770 ${username} users - -"
      "d ${stateDir}/.hermes/cron   2770 ${username} users - -"
      "d ${stateDir}/.hermes/sessions 2770 ${username} users - -"
      "d ${stateDir}/.hermes/logs   2770 ${username} users - -"
      "d ${stateDir}/.hermes/memories 2770 ${username} users - -"
      "d ${stateDir}/.hermes/plugins 2770 ${username} users - -"
      "d ${stateDir}/home           0750 ${username} users - -"
      "d ${stateDir}/workspace      2770 ${username} users - -"
    ];

    # Activation script for config and env
    system.activationScripts."hermes-general-setup" = lib.stringAfter [ "users" ] ''
      mkdir -p ${stateDir}/.hermes
      mkdir -p ${stateDir}/home
      mkdir -p ${stateDir}/workspace
      chown ${username}:users ${stateDir} ${stateDir}/.hermes ${stateDir}/home ${stateDir}/workspace
      chmod 2770 ${stateDir} ${stateDir}/.hermes ${stateDir}/workspace
      chmod 0750 ${stateDir}/home

      for _subdir in cron sessions logs memories plugins; do
        mkdir -p "${stateDir}/.hermes/$_subdir"
        chown ${username}:users "${stateDir}/.hermes/$_subdir"
        chmod 2770 "${stateDir}/.hermes/$_subdir"
      done

      # Seed .env from agenix secret (file contains just the raw value)
      ENV_FILE="${stateDir}/.hermes/.env"
      install -o ${username} -g users -m 0640 /dev/null "$ENV_FILE"
      if [ -f "${config.age.secrets.grok-api-key.path}" ]; then
        echo "XAI_API_KEY=$(cat ${config.age.secrets.grok-api-key.path})" >> "$ENV_FILE"
      fi

      # Write model config
      CONFIG_FILE="${stateDir}/.hermes/config.yaml"
      if [ ! -f "$CONFIG_FILE" ]; then
        cat > "$CONFIG_FILE" <<'HERMES_CONFIG_EOF'
    model:
      provider: xai
      default: grok-4.6
    HERMES_CONFIG_EOF
        chown ${username}:users "$CONFIG_FILE"
        chmod 0640 "$CONFIG_FILE"
      fi
    '';

    # systemd service (runs as host user)
    systemd.services.hermes-general = {
      description = "Hermes General-Purpose Agent";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];

      environment = {
        HOME = stateDir;
        HERMES_HOME = "${stateDir}/.hermes";
        HERMES_MANAGED = "true";
        MESSAGING_CWD = "${stateDir}/workspace";
      };

      serviceConfig = {
        User = username;
        WorkingDirectory = "${stateDir}/workspace";

        ExecStart = "${hermesPkg}/bin/hermes gateway";

        Restart = "always";
        RestartSec = 5;

        UMask = "0007";

        PrivateTmp = true;
      };

      path = [
        hermesPkg
        pkgs.bash
        pkgs.coreutils
        pkgs.git
      ];
    };
}
