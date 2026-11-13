#!/bin/sh
# Each is optional. AUTHORIZED_KEY: a public key drakkar signs in with; PASSWORD: drakkar's password, else the
# account takes keys only; HOST_ID: the host's id, kept where drakkar-host keeps it.
set -eu
[ -f /etc/ssh/ssh_host_ed25519_key ] || ssh-keygen -q -t ed25519 -N '' -f /etc/ssh/ssh_host_ed25519_key
if [ -n "${AUTHORIZED_KEY:-}" ]; then
    install -d -m 700 -o drakkar -g drakkar /home/drakkar/.ssh
    printf '%s\n' "$AUTHORIZED_KEY" >/home/drakkar/.ssh/authorized_keys
    chown drakkar:drakkar /home/drakkar/.ssh/authorized_keys
    chmod 600 /home/drakkar/.ssh/authorized_keys
fi
# A locked account ("!") cannot sign in at all, keys included: "*" takes keys and no password.
if [ -n "${PASSWORD:-}" ]; then
    printf 'drakkar:%s\n' "$PASSWORD" | chpasswd
else
    printf 'drakkar:*\n' | chpasswd -e
fi
if [ -n "${HOST_ID:-}" ]; then
    state=/home/drakkar/.drakkar-host/state
    install -d -m 700 -o drakkar -g drakkar "$state"
    # As drakkar-host keeps it: the id, then the machine's id it belongs to.
    machine=$(cat /etc/machine-id /var/lib/dbus/machine-id 2>/dev/null | grep -m 1 . || true)
    printf '%s\n%s\n' "$HOST_ID" "$machine" >"$state/host-id"
    chown drakkar:drakkar "$state/host-id"
    chmod 600 "$state/host-id"
fi
mkdir -p /run/sshd
exec /usr/sbin/sshd -D -e
