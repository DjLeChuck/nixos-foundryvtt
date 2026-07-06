{ config, lib, pkgs, ... }:

let
  cfg = config.services.foundryvtt-gnome-extension;
  extensionPkg = pkgs.callPackage ../gnome-extension/package.nix { };
  uuid = extensionPkg.extensionUuid;
in
{
  options.services.foundryvtt-gnome-extension = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether to install the FoundryVTT Instances GNOME Shell extension
        (top-bar indicator + start/stop controls for `foundryvtt-*.service`
        units) and the polkit rule that lets `controlGroup` members manage
        those units without a password prompt. Entirely optional; the
        server-side module works fully without it. Only meaningful when the
        GNOME desktop runs on the same machine as the FoundryVTT services —
        the extension talks to systemd over the local system D-Bus, not over
        the network.
      '';
    };

    controlGroup = lib.mkOption {
      type = lib.types.str;
      default = "foundryvtt-control";
      description = ''
        Group whose members can start/stop/restart `foundryvtt-*.service`
        units without a password, via a scoped polkit rule. Deliberately
        separate from the file-access `foundryvtt` group.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    security.polkit.enable = true;
    security.polkit.extraConfig = ''
      polkit.addRule(function(action, subject) {
          if (action.id != "org.freedesktop.systemd1.manage-units") {
              return polkit.Result.NOT_HANDLED;
          }

          var unit = action.lookup("unit");
          if (!unit || !/^foundryvtt-[^\/]+\.service$/.test(unit)) {
              return polkit.Result.NOT_HANDLED;
          }

          var verb = action.lookup("verb");
          if (verb && ["start", "stop", "restart"].indexOf(verb) == -1) {
              return polkit.Result.NOT_HANDLED;
          }

          if (subject.isInGroup("${cfg.controlGroup}")) {
              return polkit.Result.YES;
          }

          return polkit.Result.NOT_HANDLED;
      });
    '';

    users.groups.${cfg.controlGroup} = { };

    environment.systemPackages = [ extensionPkg ];

    programs.dconf.enable = true;
    programs.dconf.profiles.user.databases = [
      { settings."org/gnome/shell".enabled-extensions = [ uuid ]; }
    ];
  };
}
