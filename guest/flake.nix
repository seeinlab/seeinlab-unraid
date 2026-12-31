{
  description = "unraid-nix: NixOS guest (microVM on Cloud Hypervisor) that manages an Unraid host";

  # nixpkgs is the same revision as ~/.config/nixos, so the binary cache already has most paths.
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/02c087f3fe673c9e317f206a627cb6b910336dbe";
  inputs.comin = {
    url = "github:nlewo/comin";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = { self, nixpkgs, comin }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      # comin looks up nixosConfigurations.<networking.hostName>, so the name is fixed.
      guest = nixpkgs.lib.nixosSystem {
        inherit system;
        specialArgs = { inherit comin; };
        modules = [
          "${nixpkgs}/nixos/modules/profiles/minimal.nix"
          comin.nixosModules.comin
          ./guest.nix
        ];
      };
    in
    {
      nixosConfigurations.unraid = guest;
      packages.${system} = {
        kernel = guest.config.system.build.kernel;
        initrd = guest.config.system.build.initialRamdisk;
        # Root filesystem as a raw ext4 image (label "nixos"). comin then switches it in place.
        disk = import "${nixpkgs}/nixos/lib/make-disk-image.nix" {
          inherit (nixpkgs) lib;
          inherit pkgs;
          config = guest.config;
          format = "raw";
          partitionTableType = "none";
          diskSize = 4096;
          name = "unraid-nix-root";
        };
      };
    };
}
