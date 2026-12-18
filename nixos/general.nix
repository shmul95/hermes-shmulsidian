# nixosModules.general: General-purpose Hermes Agent as a host service
# (a personal coding assistant, no container). Moved from the host's
# hermes-general.nix; the secret itself and the model choice stay in the host:
# the module takes the PATH of the API key file as a runtime string and reads
# it at activation time, so no secret is ever declared or copied here.
#
# Requires nothing from hermes-agent's NixOS module (it uses the hermes
# package directly). Inert until services.hermes-shmulsidian.general.enable.
{ self, hermes-agent }:
{ config, lib, pkgs, ... }:
let
  cfg = config.services.hermes-shmulsidian.general;
  system = pkgs.stdenv.hostPlatform.system;
  hermesPkg = hermes-agent.packages.${system}.default;
  username = toString cfg.user; # empty only while unset (assertion reports it)
  stateDir = cfg.stateDir;
    hermesWrapper = pkgs.writeShellScriptBin "hermes" ''
      export HERMES_HOME="${stateDir}/.hermes"
      export HOME="${stateDir}"
      exec ${hermesPkg}/bin/hermes "$@"
    '';
in {
  options.services.hermes-shmulsidian.general = {
    enable = lib.mkEnableOption "the general-purpose Hermes Agent service";

    user = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Host user the agent runs as (no dedicated system user). Required when enabled.";
    };

    apiKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Runtime path of a file holding the raw XAI API key value. The path is
        interpolated into the activation script; the content is read at
        activation time and never enters the Nix store. Required when enabled.
      '';
      example = "/run/secrets/xai-api-key";
    };

    model = {
      provider = lib.mkOption {
        type = lib.types.str;
        description = "Provider written to the seeded config.yaml (only when it does not exist yet).";
        example = "xai";
      };
      default = lib.mkOption {
        type = lib.types.str;
        description = "Model written to the seeded config.yaml.";
        example = "grok-4.6";
      };
    };

    stateDir = lib.mkOption {
      type = lib.types.str;
      default = "/home/${toString cfg.user}/.local/state/hermes";
      defaultText = lib.literalExpression ''"/home/''${config.services.hermes-shmulsidian.general.user}/.local/state/hermes"'';
      description = "State directory (HERMES_HOME is <stateDir>/.hermes).";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.user != null;
        message = "services.hermes-shmulsidian.general.user must be set when the general service is enabled.";
      }
      {
        assertion = cfg.apiKeyFile != null;
        message = "services.hermes-shmulsidian.general.apiKeyFile must be set (a runtime path, e.g. a path under /run/secrets) when the general service is enabled.";
      }
    ];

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
      if [ -f "${cfg.apiKeyFile}" ]; then
        echo "XAI_API_KEY=$(cat ${cfg.apiKeyFile})" >> "$ENV_FILE"
      fi

      # Write model config
      CONFIG_FILE="${stateDir}/.hermes/config.yaml"
      if [ ! -f "$CONFIG_FILE" ]; then
        cat > "$CONFIG_FILE" <<'HERMES_CONFIG_EOF'
    model:
      provider: ${cfg.model.provider}
      default: ${cfg.model.default}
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
  };
}
