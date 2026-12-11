{
  description = "torate — switchable Tor proxy for torsocks with split tunneling and throughput auto-throttling";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ];

      # The torate CLI + fish functions, installed into $out.
      mkSwitor = pkgs:
        pkgs.stdenv.mkDerivation (finalAttrs: {
          pname = "torate";
          version = "0.2.0";
          src = self;

          nativeBuildInputs = with pkgs; [ makeWrapper ];
          buildInputs = with pkgs; [ tor torsocks curl python3 ];

          # torate is shell scripts — no compile step, just install + wrap.
          installPhase = ''
            runHook preInstall

            install -Dm755 bin/torate        "$out/bin/torate"
            install -Dm755 bin/torate-torify "$out/bin/torate-torify"

            # Wrap so tor/torsocks/curl/python3 resolve in the Nix store.
            for f in "$out/bin/torate" "$out/bin/torate-torify"; do
              wrapProgram "$f" --prefix PATH : ${
                pkgs.lib.makeBinPath (with pkgs; [ tor torsocks curl python3 gnused gnutar gzip ])
              }
            done

            # fish functions -> vendor_functions.d (auto-loaded by fish).
            install -Dm644 fish/functions/torate.fish \
              "$out/share/fish/vendor_functions.d/torate.fish"
            install -Dm644 fish/functions/torate-torify.fish \
              "$out/share/fish/vendor_functions.d/torate-torify.fish"

            # tor drop-in configs (the NixOS module / manual install copies these).
            install -Dm644 etc/tor/torrc.d/socks.conf "$out/etc/tor/torrc.d/socks.conf"
            install -Dm644 etc/tor/torsocks.d/99-proxy.conf "$out/etc/tor/torsocks.d/99-proxy.conf"

            runHook postInstall
          '';

          meta = with pkgs.lib; {
            description = "Switchable Tor proxy for torsocks: split tunneling + throughput auto-throttling";
            homepage = "https://github.com/fedonra/torate";
            license = licenses.unlicense;
            platforms = systems;
            mainProgram = "torate";
          };
        });

      # NixOS module: tor daemon + speed config + nounset-patched torsocks + CLI.
      nixosModule = { config, lib, pkgs, ... }:
        let
          cfg = config.services.torate;
          toratePkg = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
          # torsocks with the nounset fix baked in via the patch file.
          torsocksPatched = pkgs.torsocks.overrideAttrs (old: {
            patches = (old.patches or [ ]) ++ [ ./patches/torsocks-nounset.patch ];
          });
        in
        {
          options.services.torate = {
            enable = lib.mkEnableOption "torate switchable Tor proxy";
            package = lib.mkPackageOption pkgs "torate" { };
            socksPort = lib.mkOption {
              type = lib.types.port;
              default = 9050;
              description = "Local SOCKS port tor listens on.";
            };
          };

          config = lib.mkIf cfg.enable {
            environment.systemPackages = [ toratePkg torsocksPatched ];

            services.tor = {
              enable = true;
              settings = {
                SOCKSPort = toString cfg.socksPort;
                SOCKSPolicy = [ "127.0.0.1:${toString cfg.socksPort}" ];
                AvoidDiskWrites = 1;
                NumEntryGuards = 4;
                MaxCircuitDirtiness = 600;
              };
            };

            environment.etc."tor/torsocks.conf".text = ''
              # torate: pinned endpoint
              TorAddress 127.0.0.1
              TorPort ${toString cfg.socksPort}
            '';
          };
        };
    in
    flake-utils.lib.eachSystem systems (system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
      in
      {
        packages = {
          default = mkSwitor pkgs;
          torate = mkSwitor pkgs;
        };
        devShells.default = pkgs.mkShell {
          packages = with pkgs; [ tor torsocks curl python3 fish shellcheck bash ];
          shellHook = ''
            echo "torate devShell — tor $(${pkgs.tor}/bin/tor --version | head -1)"
            echo "  verify: bash test/smoke.sh"
          '';
        };
        checks = {
          torate-syntax = pkgs.runCommand "torate-syntax-check" { } ''
            set -e
            ${pkgs.bash}/bin/bash -n ${self}/bin/torate
            ${pkgs.bash}/bin/bash -n ${self}/bin/torate-torify
            ${pkgs.bash}/bin/bash -n ${self}/install.sh
            ${pkgs.bash}/bin/bash -n ${self}/bootstrap.sh
            touch $out
          '';
        };
      }
    )
    // {
      nixosModules = {
        default = nixosModule;
        torate = nixosModule;
      };
    };
}
