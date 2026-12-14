{ self, hermes-agent }:
{ config, lib, pkgs, ... }:
let
  inherit (lib) mkEnableOption mkIf mkMerge mkOption types;
  cfg = config.programs.hermes-shmulsidian;
  system = pkgs.stdenv.hostPlatform.system;
in {
  # The plugin owns its dependency: importing hermes-agent's HM module here
  # (unconditionally, so options always exist) lets a consumer enable the
  # plugin without spine knowing anything about hermes-agent.
  imports = [ hermes-agent.homeManagerModules.default ];

  options.programs.hermes-shmulsidian = {
    enable = mkEnableOption "hermes-shmulsidian vault memory provider for Hermes Agent";

    package = mkOption {
      type = types.package;
      default = self.packages.${system}.default;
      description = "The hermes-shmulsidian plugin package (plugin.yaml + __init__.py).";
    };

    vaultPath = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "Runtime path to the shmulsidian vault; null leaves the plugin's ~/shmulsidian default.";
    };
  };

  config = mkMerge [
    (mkIf cfg.enable {
      # A memory plugin for an agent that is not installed is inert; install the CLI.
      programs.hermes-agent.enable = lib.mkDefault true;
      services.hermes-agent.extraPlugins = [ cfg.package ];
    })
    (mkIf (cfg.enable && cfg.vaultPath != null) {
      services.hermes-agent.environment.SHMULSIDIAN_VAULT_PATH = cfg.vaultPath;
    })
  ];
}
