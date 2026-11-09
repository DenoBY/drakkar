#!/bin/sh
# AUTHORIZED_KEY: the test's public key; LIFETIME: seconds before the container exits, so a killed test run leaves
# nothing running. The home may be a small tmpfs the test mounts: it is made the user's here.
set -eu
[ -f /etc/ssh/ssh_host_ed25519_key ] || ssh-keygen -q -t ed25519 -N '' -f /etc/ssh/ssh_host_ed25519_key
chown drakkar:drakkar /home/drakkar
chmod 755 /home/drakkar
install -d -m 700 -o drakkar -g drakkar /home/drakkar/.ssh
printf '%s\n' "$AUTHORIZED_KEY" >/home/drakkar/.ssh/authorized_keys
chown drakkar:drakkar /home/drakkar/.ssh/authorized_keys
chmod 600 /home/drakkar/.ssh/authorized_keys
# "*" takes keys and no password; a locked account ("!") would take nothing.
printf 'drakkar:*\n' | chpasswd -e
/usr/sbin/sshd -D -e &
exec sleep "${LIFETIME:-1800}"
