# Single source of truth for user identity and repository URL across host and dev VMs.
let
  sshPublicKeyBody = "AAAAC3NzaC1lZDI1NTE5AAAAIPKRjgbVIh/BJo6ckS/0k6v9NU7N4AKOxaStypFkuHpK";
in
{
  username = "denniskempin";
  fullName = "Dennis Kempin";
  email = "dennis.kempin@gmail.com";
  sshPublicKey = "ssh-ed25519 ${sshPublicKeyBody}";
  inherit sshPublicKeyBody;
  dotfilesHttpsRepo = "https://github.com/denniskempin/dotfiles.git";
}
