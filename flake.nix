{
  description = "NixOS module to run one or more FoundryVTT instances as systemd services";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
  };

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};

      testArchive = pkgs.runCommand "foundryvtt-fixture.zip"
        {
          nativeBuildInputs = [ pkgs.zip ];
        } ''
        mkdir -p build
        cp ${./tests/fixture-app/main.js} build/main.js
        cd build
        zip -q -r "$out" .
      '';
    in
    {
      nixosModules.default = {
        imports = [ ./modules/foundryvtt.nix ./modules/gnome-extension.nix ];
      };
      nixosModules.foundryvtt = self.nixosModules.default;

      packages.${system} = {
        gnome-shell-extension-foundryvtt-instances =
          pkgs.callPackage ./gnome-extension/package.nix { };
      };

      checks.${system} = {
        # Catches option/type/assertion errors by building a minimal
        # NixOS system closure that uses the module.
        eval = (nixpkgs.lib.nixosSystem {
          inherit system;
          modules = [
            self.nixosModules.default
            {
              boot.isContainer = true;
              system.stateVersion = "26.05";
              services.foundryvtt-instances.sanity.port = 30099;
            }
          ];
        }).config.system.build.toplevel;

        # Boots a real VM with a fake FoundryVTT archive and checks the
        # hardened systemd service actually starts and serves traffic.
        vmTest = pkgs.testers.nixosTest {
          name = "foundryvtt";

          nodes.machine = { pkgs, ... }: {
            imports = [ self.nixosModules.default ];

            environment.systemPackages = [ pkgs.curl ];

            services.foundryvtt-instances.test = {
              port = 30099;
              readWritePaths = [ "/srv/extra" ];
            };

            systemd.tmpfiles.rules = [ "d /srv/extra 0770 foundryvtt foundryvtt - -" ];
          };

          testScript = ''
            machine.start()
            machine.wait_for_unit("multi-user.target")

            machine.succeed(
                "install -D -m 0660 -o foundryvtt -g foundryvtt ${testArchive} /var/lib/foundryvtt/archives/test.zip"
            )
            machine.succeed("systemctl restart foundryvtt-test.service")
            machine.wait_for_unit("foundryvtt-test.service")
            machine.wait_for_open_port(30099)

            machine.succeed("curl -sf http://localhost:30099/ | grep -q foundryvtt-fixture-ok")
            machine.succeed("test -e /var/lib/foundryvtt/test/data/started")

            # readWritePaths punches a hole in ProtectSystem=strict.
            machine.succeed("systemctl show -p ReadWritePaths --value foundryvtt-test.service | grep -q /srv/extra")
            pid = machine.succeed("systemctl show -p MainPID --value foundryvtt-test.service").strip()
            machine.succeed(f"nsenter -t {pid} -m -- setpriv --reuid foundryvtt --regid foundryvtt --clear-groups touch /srv/extra/probe")
            machine.fail(f"nsenter -t {pid} -m -- setpriv --reuid foundryvtt --regid foundryvtt --clear-groups touch /etc/probe")
          '';
        };

        # Verifies the polkit rule behind the optional GNOME extension: a
        # member of the control group can start/stop foundryvtt-*.service
        # without a password, a non-member is denied, and root is unaffected.
        # This is the only part of that feature testable headlessly — the
        # extension's UI must be checked manually on a real GNOME session.
        polkitTest = pkgs.testers.nixosTest {
          name = "foundryvtt-gnome-extension-polkit";

          nodes.machine = { pkgs, ... }: {
            imports = [ self.nixosModules.default ];

            services.foundryvtt-instances.test.port = 30098;
            services.foundryvtt-gnome-extension.enable = true;

            users.users.allowed = {
              isNormalUser = true;
              extraGroups = [ "foundryvtt-control" ];
            };
            users.users.denied = {
              isNormalUser = true;
            };
          };

          testScript = ''
            machine.start()
            machine.wait_for_unit("multi-user.target")
            machine.wait_for_unit("polkit.service")

            machine.succeed(
                "install -D -m 0660 -o foundryvtt -g foundryvtt ${testArchive} /var/lib/foundryvtt/archives/test.zip"
            )

            start_cmd = (
                "busctl call --system org.freedesktop.systemd1 /org/freedesktop/systemd1 "
                "org.freedesktop.systemd1.Manager StartUnit ss foundryvtt-test.service replace"
            )
            stop_cmd = (
                "busctl call --system org.freedesktop.systemd1 /org/freedesktop/systemd1 "
                "org.freedesktop.systemd1.Manager StopUnit ss foundryvtt-test.service replace"
            )

            # foundryvtt-control member: no password prompt, call succeeds.
            machine.succeed(f"runuser -u allowed -- {start_cmd}")
            machine.wait_for_unit("foundryvtt-test.service")
            machine.succeed(f"runuser -u allowed -- {stop_cmd}")

            # Non-member: denied.
            machine.fail(f"runuser -u denied -- {start_cmd}")

            # Root is unaffected by this rule and can always control the unit.
            machine.succeed("systemctl start foundryvtt-test.service")
            machine.wait_for_unit("foundryvtt-test.service")
          '';
        };
      };
    };
}
