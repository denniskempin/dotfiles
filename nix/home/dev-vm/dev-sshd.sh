#!/usr/bin/env sh
# Inetd-mode SSH daemon wrapper for Fly.io Sprites (and other proxy-based VMs).
exec sshd -i \
  -f /dev/null \
  -h "$HOME/.ssh/host_ed25519_key" \
  -o UsePAM=no \
  -o PidFile=none \
  -o PasswordAuthentication=no \
  -o KbdInteractiveAuthentication=no \
  -o PubkeyAuthentication=yes \
  -o AuthorizedKeysFile=.ssh/authorized_keys \
  -o AllowAgentForwarding=yes \
  -o "Subsystem sftp internal-sftp"
