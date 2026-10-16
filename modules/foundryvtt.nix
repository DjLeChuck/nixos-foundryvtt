{ config, lib, pkgs, ... }:

let
  cfg = config.services.foundryvtt-instances;

  instanceModule = { name, config, ... }: {
    options = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Whether to create this instance (its systemd service and related
          resources). Does not control whether the service starts
          automatically — see `autoStart`.
        '';
      };

      user = lib.mkOption {
        type = lib.types.str;
        default = "foundryvtt";
        description = "System user this instance's service runs as. Must already exist if overridden.";
      };

      group = lib.mkOption {
        type = lib.types.str;
        default = "foundryvtt";
        description = "System group this instance's service runs as. Must already exist if overridden.";
      };

      port = lib.mkOption {
        type = lib.types.port;
        example = 30013;
        description = "TCP port this FoundryVTT instance listens on.";
      };

      openFirewall = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether to open `port` in the firewall for this instance.";
      };

      autoStart = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Whether to automatically start this instance's service at boot
          (adds it to `multi-user.target`). Off by default: the service
          unit is still created and can be started manually
          (`systemctl start foundryvtt-<name>.service`), but nothing runs
          without an explicit action from the admin.
        '';
      };

      archive = lib.mkOption {
        type = lib.types.path;
        default = "/var/lib/foundryvtt/archives/${name}.zip";
        example = "/var/lib/foundryvtt/archives/v14.zip";
        description = ''
          Manually downloaded FoundryVTT .zip archive for this instance's
          version. FoundryVTT cannot be redistributed, so this file must be
          placed here by hand before the instance can start.
        '';
      };

      readWritePaths = lib.mkOption {
        type = lib.types.listOf lib.types.path;
        default = [ ];
        example = [ "/srv/development/foundryvtt/systems" ];
        description = ''
          Extra paths the sandboxed service may write to. Needed because
          `ProtectSystem=strict` makes the whole filesystem read-only for the
          service. This only lifts the sandbox restriction: Unix permissions
          (owner/group/ACL) on these paths must still allow `user` to write —
          manage them on the consuming side.
        '';
      };

      nodePackage = lib.mkOption {
        type = lib.types.package;
        default = pkgs.nodejs;
        description = "Node.js package used to run this instance (override if the version requires an older one).";
      };
    };
  };

  enabledInstances = lib.filterAttrs (_: instance: instance.enable) cfg;

  stateDirName = name: sub: "foundryvtt/${name}/${sub}";
  dataDirOf = name: "/var/lib/${stateDirName name "data"}";
  appDirOf = name: "/var/lib/${stateDirName name "app"}";

  mkFoundryService = name: instance:
    let
      dataDir = dataDirOf name;
      appDir = appDirOf name;

      extractScript = pkgs.writeShellScript "foundryvtt-${name}-extract" ''
        test -e ${lib.escapeShellArg "${appDir}/main.js"} || \
          ${pkgs.unzip}/bin/unzip -q ${lib.escapeShellArg instance.archive} -d ${lib.escapeShellArg appDir}
      '';
    in
    {
      description = "FoundryVTT (${name})";
      wantedBy = lib.optional instance.autoStart "multi-user.target";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];

      serviceConfig = {
        ExecStartPre = "${extractScript}";
        ExecStart = "${instance.nodePackage}/bin/node ${appDir}/main.js --port=${toString instance.port} --dataPath=${dataDir}";

        User = instance.user;
        Group = instance.group;

        StateDirectory = [ (stateDirName name "data") (stateDirName name "app") ];
        # setgid (leading 2) so files/dirs created by either the service or a
        # human member of the `foundryvtt` group keep group ownership, and
        # the group gets full rwx — lets a human freely edit/delete instance
        # data without needing root.
        StateDirectoryMode = "2770";

        Restart = "on-failure";
        RestartSec = 5;

        # --- Sandboxing (systemd-analyze security checklist) ---
        NoNewPrivileges = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectSystem = "strict";
        ReadWritePaths = instance.readWritePaths;
        ProtectHome = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        ProtectControlGroups = true;
        ProtectClock = true;
        ProtectHostname = true;
        ProtectProc = "invisible";
        ProcSubset = "pid";
        RestrictSUIDSGID = true;
        RestrictNamespaces = true;
        RestrictRealtime = true;
        # AF_NETLINK (+ AF_PACKET) are required for network interface
        # enumeration (Node's os.networkInterfaces(), used by Foundry's UPnP
        # client) — glibc's getifaddrs() needs both to fully resolve
        # interface addresses/hardware info. Without them libuv's
        # uv_interface_addresses() fails with ENOTSUP and Foundry crashes.
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" "AF_NETLINK" "AF_PACKET" ];
        LockPersonality = true;
        RemoveIPC = true;
        CapabilityBoundingSet = [ ];
        AmbientCapabilities = [ ];
        SystemCallFilter = [ "@system-service" ];
        # 0007 (vs. the stricter 0027) so files the service creates stay
        # group-writable — see StateDirectoryMode above.
        UMask = "0007";
        # MemoryDenyWriteExecute is intentionally left unset: Node's V8 JIT
        # needs writable+executable memory pages, so enabling it breaks Node
        # at runtime.
      };
    };
in
{
  options.services.foundryvtt-instances = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule instanceModule);
    default = { };
    description = "FoundryVTT instances to run in parallel (one per version).";
  };

  config = lib.mkIf (enabledInstances != { }) {
    users.groups.foundryvtt = { };
    users.users.foundryvtt = {
      isSystemUser = true;
      group = "foundryvtt";
      description = "FoundryVTT service user";
    };

    # Independent of any instance's lifecycle so archives can be dropped in
    # (e.g. via scp) before an instance is ever started.
    systemd.tmpfiles.rules = [
      "d /var/lib/foundryvtt/archives 2770 foundryvtt foundryvtt - -"
    ];

    systemd.services = lib.mapAttrs'
      (name: instance: lib.nameValuePair "foundryvtt-${name}" (mkFoundryService name instance))
      enabledInstances;

    networking.firewall.allowedTCPPorts =
      lib.mapAttrsToList (_: instance: instance.port)
        (lib.filterAttrs (_: instance: instance.openFirewall) enabledInstances);

    assertions = [
      {
        assertion =
          let ports = lib.mapAttrsToList (_: instance: instance.port) enabledInstances;
          in lib.length ports == lib.length (lib.unique ports);
        message = "services.foundryvtt-instances: two or more instances share the same port.";
      }
    ];
  };
}
