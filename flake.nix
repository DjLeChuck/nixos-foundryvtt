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
      nixosModules.default = import ./modules/foundryvtt.nix;
      nixosModules.foundryvtt = self.nixosModules.default;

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

            services.foundryvtt-instances.test.port = 30099;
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
          '';
        };
      };
    };
}
