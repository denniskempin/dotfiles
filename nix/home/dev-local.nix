# Home configuration for the local isolated Linux dev VM (OrbStack dev-local).
# Uses Touch-ID-gated 1Password SSH agent forwarding and SSH commit signing.
{ pkgs, ... }:
{
  imports = [
    ./common/dev-vm-base.nix
    ./common/git-signing.nix
  ];

  home.packages = with pkgs; [
    openssh
  ];

  # Pin GitHub's official SSH host keys so non-interactive `git clone git@github.com:...`
  # verifies github.com without TOFU prompts while keeping ~/.ssh/known_hosts writable.
  home.file.".ssh/known_hosts_github".text = ''
    github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
    github.com ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBEmKSENjQEezOmxkZMy7opKgwFB9nkt5YRrYMjNuG5N87uRgg6CLrbo5wAdT/y6v0mKV0U2w0WZ2YB/++Tpockg=
  '';

  home.file.".ssh/config".text = ''
    Host github.com
      UserKnownHostsFile ~/.ssh/known_hosts_github ~/.ssh/known_hosts
  '';
}
