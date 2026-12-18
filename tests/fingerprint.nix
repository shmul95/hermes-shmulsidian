# Evaluation fingerprint of what EXISTING consumers see (W8).
#   import ./tests/fingerprint.nix { flake = <this flake>; system = "x86_64-linux"; }
# `default` = nixosModules.default alone in a NixOS system that has
# hermes-agent's module (the shape hosts uses today).
# `hm` = sorted option inventory of programs.hermes-shmulsidian.* in a Home
# Manager evaluation of homeManagerModules.default.
{ flake, system ? "x86_64-linux" }:
let
  nixpkgs = flake.inputs.nixpkgs;
  hermes-agent = flake.inputs.hermes-agent;
  home-manager = hermes-agent.inputs.home-manager;
  lib = nixpkgs.lib;
  pkgs = nixpkgs.legacyPackages.${system};
  sys = nixpkgs.lib.nixosSystem {
    inherit system;
    modules = [
      hermes-agent.nixosModules.default
      flake.nixosModules.default
      {
        boot.loader.grub.enable = false;
        fileSystems."/" = { device = "/dev/null"; fsType = "ext4"; };
        system.stateVersion = "25.05";
        services.hermes-agent.enable = true;
      }
    ];
  };
  c = sys.config;
  hm = home-manager.lib.homeManagerConfiguration {
    inherit pkgs;
    modules = [
      flake.homeManagerModules.default
      { home = { username = "u"; homeDirectory = "/home/u"; stateVersion = "25.05"; }; }
    ];
  };
  inventory =
    let
      walk = prefix: opts:
        lib.concatLists (lib.mapAttrsToList (n: v:
          if lib.isOption v then [ (prefix + n) ]
          else if builtins.isAttrs v then walk (prefix + n + ".") v
          else [ ]) opts);
    in lib.sort (a: b: a < b) (walk "" hm.options.programs.hermes-shmulsidian);
in {
  default = {
    extraPluginNames = map (p: p.name or (builtins.baseNameOf (toString p))) c.services.hermes-agent.extraPlugins;
    unit = let u = c.systemd.services.shmulsidian-semantic; in {
      inherit (u) description wantedBy before after;
      serviceConfig = u.serviceConfig // { ExecStart = toString u.serviceConfig.ExecStart; };
      setupScriptText = builtins.readFile u.serviceConfig.ExecStart;
    };
    tmpfiles = lib.filter (r: lib.hasInfix "shmulsidian" r) c.systemd.tmpfiles.rules;
  };
  hm = inventory;
}
