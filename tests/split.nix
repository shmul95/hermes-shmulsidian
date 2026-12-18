# Evaluation tests for nixosModules.container / .general and the
# existing-consumer guarantee (W8). Every test is a named boolean; a failing or
# throwing test turns the check red.
{ flake, system ? "x86_64-linux" }:
let
  nixpkgs = flake.inputs.nixpkgs;
  hermes-agent = flake.inputs.hermes-agent;
  lib = nixpkgs.lib;
  pkgs = nixpkgs.legacyPackages.${system};

  # Minimal stand-in for agenix so the host's ORIGINAL files can be evaluated
  # as the reference side of the differential tests. Not used by the modules.
  ageStub = { lib, ... }: {
    options.age.secrets = lib.mkOption {
      default = { };
      type = lib.types.attrsOf (lib.types.submodule ({ name, ... }: {
        options = {
          file = lib.mkOption { type = lib.types.anything; default = null; };
          owner = lib.mkOption { type = lib.types.str; default = "root"; };
          group = lib.mkOption { type = lib.types.str; default = "root"; };
          mode = lib.mkOption { type = lib.types.str; default = "0400"; };
          path = lib.mkOption { type = lib.types.str; default = "/run/agenix/${name}"; };
        };
      }));
    };
  };

  base = {
    boot.loader.grub.enable = false;
    fileSystems."/" = { device = "/dev/null"; fsType = "ext4"; };
    system.stateVersion = "25.05";
  };

  mk = modules: (nixpkgs.lib.nixosSystem {
    inherit system;
    specialArgs = {
      username = "u";
      inputs = {
        inherit hermes-agent;
        hermes-shmulsidian = flake;
        secrets = "/nonexistent-secrets";
      };
    };
    modules = [ base hermes-agent.nixosModules.default ] ++ modules;
  }).config;

  agentOn = { services.hermes-agent.enable = true; };
  containerOn = { services.hermes-shmulsidian.container.enable = true; };
  generalCfg = {
    services.hermes-shmulsidian.general = {
      enable = true;
      user = "u";
      apiKeyFile = "/run/agenix/grok-api-key";
      model = { provider = "xai"; default = "grok-4.6"; };
    };
  };
  hostsDir = ./fixtures/hosts;

  names = map (p: lib.getName p);
  dp = map (p: p.drvPath);
  failedAssertions = c: lib.filter (a: !a.assertion) c.assertions;

  # ---- systems -----------------------------------------------------------
  inert = mk [ flake.nixosModules.default flake.nixosModules.container flake.nixosModules.general ];

  cOn = mk [ flake.nixosModules.default flake.nixosModules.container agentOn containerOn ];

  cHost = mk [
    flake.nixosModules.default flake.nixosModules.container agentOn containerOn
    {
      services.hermes-agent.settings.model = { provider = "p"; default = "m"; };
      services.hermes-agent.container.extraVolumes = [ "/a:/b" ];
      services.hermes-agent.container.extraOptions = [ "--x" ];
    }
  ];

  # Container module without nixosModules.default: must trip its assertion.
  cNoDefault = mk [ flake.nixosModules.container agentOn containerOn ];

  gOn = mk [ flake.nixosModules.general generalCfg ];
  gNoKey = mk [
    flake.nixosModules.general
    { services.hermes-shmulsidian.general = { enable = true; user = "u"; model = { provider = "xai"; default = "m"; }; }; }
  ];

  # Differential: the host's original files (fixtures) vs new modules + residual.
  refC = mk [ ageStub flake.nixosModules.default agentOn (hostsDir + "/hermes.nix") ];
  newC = mk [ ageStub flake.nixosModules.default flake.nixosModules.container containerOn (hostsDir + "/hermes-residual.nix") ];
  refG = mk [ ageStub (hostsDir + "/hermes-general.nix") ];
  newG = mk [ ageStub flake.nixosModules.general generalCfg ];

  svc = c: c.systemd.services.hermes-general;
  gFp = c: {
    unit = builtins.toJSON {
      inherit (svc c) description wantedBy after wants environment serviceConfig;
      path = names (svc c).path;
    };
    activation = c.system.activationScripts."hermes-general-setup".text;
    tmpfiles = c.systemd.tmpfiles.rules;
    pkgs = dp c.environment.systemPackages;
  };

  cFp = c: {
    settings = builtins.toJSON c.services.hermes-agent.settings;
    plugins = dp c.services.hermes-agent.extraPlugins;
    pyPkgs = dp c.services.hermes-agent.extraPythonPackages;
    volumes = c.services.hermes-agent.container.extraVolumes;
    options = lib.sort (a: b: a < b) c.services.hermes-agent.container.extraOptions;
    enabled = c.services.hermes-agent.container.enable;
  };

  # ---- text and byte checks ----------------------------------------------
  codeOf = f: lib.concatStringsSep "\n"
    (lib.filter (l: builtins.match "[[:space:]]*#.*" l == null) (lib.splitString "\n" (builtins.readFile f)));
  moduleCode = map codeOf [ ../nixos/container.nix ../nixos/general.nix ];
  hasAny = pats: s: lib.any (p: builtins.match ".*${p}.*" (builtins.replaceStrings [ "\n" ] [ " " ] s) != null) pats;

  pluginFiles = [
    "local-extract/plugin.yaml" "local-extract/__init__.py" "local-extract/provider.py"
    "vault-perms/plugin.yaml" "vault-perms/__init__.py"
  ];
  sha = f: builtins.hashFile "sha256" f;
  pluginsSame = lib.all (f: sha (../nixos/plugins + "/${f}") == sha (hostsDir + "/hermes-plugins/${f}")) pluginFiles;
  # selftest of the comparison: same bytes hash equal, one byte less differs.
  hashSelftest =
    let s = builtins.readFile (../nixos/plugins/vault-perms/__init__.py);
    in builtins.hashString "sha256" s == builtins.hashString "sha256" s
       && builtins.hashString "sha256" s != builtins.hashString "sha256" (builtins.substring 1 (builtins.stringLength s) s);

  # ---- existing consumers (W8) -------------------------------------------
  fp = import ./fingerprint.nix { inherit flake system; };
  recordedDefault = builtins.fromJSON (builtins.readFile ./fixtures/default-module-main.json);
  recordedHm = builtins.fromJSON (builtins.readFile ./fixtures/hm-options-main.json);
  same = a: b: a == b;
  liveDefault = fp.default;

  # ---- test table ---------------------------------------------------------
  tests = {
    "1-inert-agent-disabled" = !inert.services.hermes-agent.enable;
    "1-inert-no-general-unit" = !(inert.systemd.services ? hermes-general);
    "1-inert-no-new-plugins" = names inert.services.hermes-agent.extraPlugins == [ ];
    "1-inert-no-settings" = !(inert.services.hermes-agent.settings ? web);
    "1-inert-no-assertion-failures" = failedAssertions inert == [ ];

    "2-plugin-order" = names cOn.services.hermes-agent.extraPlugins
      == [ "local-extract" "vault-perms" "hermes-shmulsidian" ];
    "2-python-extras" = names cOn.services.hermes-agent.extraPythonPackages
      == names (refC.services.hermes-agent.extraPythonPackages)
      && lib.length cOn.services.hermes-agent.extraPythonPackages == 2;
    "2-web" = cOn.services.hermes-agent.settings.web == { search_backend = "ddgs"; extract_backend = "local-extract"; };
    "2-plugins-enabled" = cOn.services.hermes-agent.settings.plugins.enabled == [ "local-extract" "vault-perms" ];
    "2-memory" = cOn.services.hermes-agent.settings.memory.provider == "shmulsidian";
    "2-cron-toolsets" = cOn.services.hermes-agent.settings.platform_toolsets.cron == [ "web" "x_search" "skills" "file" "memory" ];
    "2-extra-options" = lib.all (o: lib.elem o cOn.services.hermes-agent.container.extraOptions) [
      "--volume=/etc/ssl/certs/ca-certificates.crt:/etc/ssl/certs-host/ca-certificates.crt:ro"
      "--env=SSL_CERT_FILE=/etc/ssl/certs-host/ca-certificates.crt"
    ];
    "2-no-entrypoint-in-module" = !(lib.any (lib.hasPrefix "--entrypoint") cOn.services.hermes-agent.container.extraOptions);
    "2-container-enabled" = cOn.services.hermes-agent.container.enable;
    "2-semantic-unit-still-present" = cOn.systemd.services ? shmulsidian-semantic;
    "2-no-assertion-failures" = failedAssertions cOn == [ ];
    "2-needs-default-module" = lib.length (failedAssertions cNoDefault) == 1;

    "3-no-duplicate-plugin" = let n = names cOn.services.hermes-agent.extraPlugins; in n == lib.unique n;
    "3-no-mkForce-in-modules" = !(lib.any (hasAny [ "mkForce" ]) moduleCode);

    "4-host-model-merges" = cHost.services.hermes-agent.settings.model == { provider = "p"; default = "m"; }
      && cHost.services.hermes-agent.settings.web.search_backend == "ddgs";
    "4-host-volumes-kept" = cHost.services.hermes-agent.container.extraVolumes == [ "/a:/b" ];
    "4-host-options-merged" = lib.elem "--x" cHost.services.hermes-agent.container.extraOptions
      && lib.elem "--env=SSL_CERT_FILE=/etc/ssl/certs-host/ca-certificates.crt" cHost.services.hermes-agent.container.extraOptions;

    "5-unit-exists" = gOn.systemd.services ? hermes-general;
    "5-unit-user" = gOn.systemd.services.hermes-general.serviceConfig.User == "u";
    "5-unit-execstart" = lib.hasSuffix "/bin/hermes gateway" gOn.systemd.services.hermes-general.serviceConfig.ExecStart;
    "5-activation-key-path" = lib.hasInfix "/run/agenix/grok-api-key" gOn.system.activationScripts."hermes-general-setup".text;
    "5-activation-model" = lib.hasInfix "provider: xai\n" gOn.system.activationScripts."hermes-general-setup".text
      && lib.hasInfix "default: grok-4.6\n" gOn.system.activationScripts."hermes-general-setup".text;
    "5-tmpfiles-nine" = lib.length (lib.filter (r: lib.hasPrefix "d /home/u/.local/state/hermes" r) gOn.systemd.tmpfiles.rules) == 9;
    "5-no-assertion-failures" = failedAssertions gOn == [ ];
    "5-diff-container-vs-hosts-original" = same (cFp refC) (cFp newC);
    "5-diff-general-vs-hosts-original" = same (gFp refG) (gFp newG);

    "6-no-secret-tooling" = !(lib.any (hasAny [ "age\\.secrets" "agenix" "inputs\\.secrets" "sops" ]) moduleCode);
    "6-apikey-no-default" = (lib.filter (a: a.assertion == false) gNoKey.assertions) != [ ]
      && lib.length (failedAssertions gNoKey) == 1;
    "6-apikey-default-null" = gNoKey.services.hermes-shmulsidian.general.apiKeyFile == null;

    "7-plugins-byte-identical" = pluginsSame;
    "7-hash-selftest" = hashSelftest;

    "8-default-module-fingerprint" = same liveDefault recordedDefault;
    "8-hm-options-inventory" = (lib.filter (o: !(lib.elem o recordedHm)) fp.hm) == [ "shmulsidian.enable" ]
      && lib.all (o: lib.elem o fp.hm) recordedHm;
    "8-control-planted-unit-text" = !(same (liveDefault // { unit = liveDefault.unit // { description = "changed"; }; }) recordedDefault);
    "8-control-planted-option" = !(lib.all (o: lib.elem o (lib.remove "enable" fp.hm)) recordedHm);
  };

  results = lib.mapAttrs (_: v:
    let r = builtins.tryEval (builtins.deepSeq v v);
    in r.success && r.value == true) tests;
  failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) results);
in
pkgs.runCommand "hermes-shmulsidian-split" { passthru = { inherit results tests; }; } (
  if failed == [ ] then ''
    echo "all ${toString (lib.length (lib.attrNames results))} tests passed"
    touch $out
  '' else ''
    echo "FAILED: ${lib.concatStringsSep " " failed}" >&2
    exit 1
  ''
)
