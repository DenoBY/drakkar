#!/bin/sh
# AUTHORIZED_KEY: the test's public key; PASSWORD: the user's password for the askpass tests.
set -eu
[ -f /etc/ssh/ssh_host_ed25519_key ] || ssh-keygen -q -t ed25519 -N '' -f /etc/ssh/ssh_host_ed25519_key
printf '%s\n' "$AUTHORIZED_KEY" >/home/drakkar/.ssh/authorized_keys
chown drakkar:drakkar /home/drakkar/.ssh/authorized_keys
chmod 600 /home/drakkar/.ssh/authorized_keys
printf 'drakkar:%s\n' "$PASSWORD" | chpasswd 2>/dev/null
exec /usr/sbin/sshd -D -e
