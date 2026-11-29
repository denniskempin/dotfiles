{
  description = "Dotfiles for macOS (nix-darwin) and Linux (standalone home-manager)";

  inputs = {
    # Host inputs (updated promptly for macOS security fixes).
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    nix-darwin.url = "github:nix-darwin/nix-darwin/master";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";

    home-manager.url = "github:nix-community/home-manager/master";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";

    # Dev VM inputs (updated independently on a 2-week soak delay).
    nixpkgs-dev.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    home-manager-dev.url = "github:nix-community/home-manager/master";
    home-manager-dev.inputs.nixpkgs.follows = "nixpkgs-dev";

    nix-homebrew.url = "github:zhaofengli/nix-homebrew";

    homebrew-core = {
      url = "github:homebrew/homebrew-core";
      flake = false;
    };
    homebrew-cask = {
      url = "github:homebrew/homebrew-cask";
      flake = false;
    };
  };

  outputs =
    inputs@{
      nixpkgs,
      nixpkgs-dev,
      nix-darwin,
      home-manager,
      home-manager-dev,
      nix-homebrew,
      ...
    }:
    let
      identity = import ./nix/identity.nix;

      # A Mac is nix/hosts/<hostname>.nix plus one line below.
      mkDarwin =
        hostname:
        nix-darwin.lib.darwinSystem {
          specialArgs = { inherit inputs; };
          modules = [
            ./nix/darwin
            ./nix/hosts/${hostname}.nix
            home-manager.darwinModules.home-manager
            nix-homebrew.darwinModules.nix-homebrew
          ];
        };

      # Non-NixOS Linux. Apply with `home-manager switch --flake ~/dotfiles#<name>`.
      # Standalone home-manager does not write nix.conf, so the first switch is
      #   nix --extra-experimental-features 'nix-command flakes' \
      #     run home-manager -- switch --flake ~/dotfiles#<name>
      mkHome =
        {
          system,
          username ? identity.username,
          homeDirectory ? "/home/${username}",
          modules ? [
            ./nix/home/linux.nix
          ],
          pkgsInput ? nixpkgs,
          hmInput ? home-manager,
        }:
        hmInput.lib.homeManagerConfiguration {
          pkgs = import pkgsInput {
            inherit system;
            config.allowUnfree = true;
          };
          modules = modules ++ [
            { home = { inherit username homeDirectory; }; }
          ];
        };

      systems = [
        "aarch64-darwin"
        "x86_64-linux"
        "aarch64-linux"
      ];

      # Devcontainer home-manager configuration. Pass --impure so $USER and $HOME
      # resolve to the container user; pure eval falls back to vscode.
      mkDevcontainer =
        system:
        let
          envUser = builtins.getEnv "USER";
          envHome = builtins.getEnv "HOME";
          username = if envUser != "" then envUser else "vscode";
        in
        mkHome {
          inherit system username;
          homeDirectory =
            if envHome != "" then
              envHome
            else if username == "root" then
              "/root"
            else
              "/home/${username}";
          modules = [ ./nix/home/devcontainer.nix ];
        };

      # Isolated dev VM configuration (local OrbStack with SSH agent forwarding,
      # or remote Fly.io Sprite with Sprites Connector).
      # Pass --impure so $USER and $HOME resolve to the guest user (e.g. denniskempin or sprite).
      mkDevVmProfile =
        module: system:
        let
          envUser = builtins.getEnv "USER";
          envHome = builtins.getEnv "HOME";
          username = if envUser != "" then envUser else identity.username;
        in
        mkHome {
          inherit system username;
          pkgsInput = nixpkgs-dev;
          hmInput = home-manager-dev;
          homeDirectory =
            if envHome != "" then
              envHome
            else if username == "root" then
              "/root"
            else
              "/home/${username}";
          modules = [ module ];
        };

      mkDevLocal = mkDevVmProfile ./nix/home/dev-local.nix;
      mkDevRemote = mkDevVmProfile ./nix/home/dev-remote.nix;
    in
    {
      darwinConfigurations = {
        "Denniss-MacBook-Pro" = mkDarwin "Denniss-MacBook-Pro";
      };

      # home-manager looks up "$USER@$(hostname)" first, then "$USER", so the
      # plain entry covers any x86_64 machine with this home directory.
      homeConfigurations = {
        "${identity.username}" = mkHome {
          system = "x86_64-linux";
          homeDirectory = "/usr/local/google/home/${identity.username}";
        };
        "devcontainer-x86_64" = mkDevcontainer "x86_64-linux";
        "devcontainer-aarch64" = mkDevcontainer "aarch64-linux";
        "dev-local-x86_64" = mkDevLocal "x86_64-linux";
        "dev-local-aarch64" = mkDevLocal "aarch64-linux";
        "dev-remote-x86_64" = mkDevRemote "x86_64-linux";
        "dev-remote-aarch64" = mkDevRemote "aarch64-linux";
      };

      checks = nixpkgs.lib.genAttrs systems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          shell-syntax =
            pkgs.runCommand "shell-syntax"
              {
                nativeBuildInputs = [ pkgs.bash ];
              }
              ''
                cd ${./.}
                bash -n install.sh scripts/*.sh nix/home/dev-vm/*.sh configs/bash/bashrc
                touch "$out"
              '';
        }
      );

      formatter = nixpkgs.lib.genAttrs systems (
        system: nixpkgs.legacyPackages.${system}.nixfmt-tree
      );
    };
}
