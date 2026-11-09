# A Linux server with systemd as PID 1, for the daemon's systemd user unit: Ubuntu, sshd with PAM so a login over
# ssh starts the user's systemd, and drakkar-host where a Mac installs it. It runs only as
#   docker run --privileged --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw --tmpfs /run --tmpfs /run/lock \
#     --tmpfs /tmp <image>
# and the test writes the key drakkar signs in with into ~/.ssh/authorized_keys once it runs.
# ubuntu:24.04, as ubuntu.Dockerfile.
FROM ubuntu:24.04@sha256:fe81560990fae86dc4743202b2cb4d3df98d0bcf949173cecef15ce1127ef852
RUN apt-get update \
    && apt-get install -y --no-install-recommends systemd systemd-sysv dbus dbus-user-session libpam-systemd \
        openssh-server ca-certificates curl \
    && rm -rf /var/lib/apt/lists/* \
    && useradd -m -s /bin/sh drakkar \
    && printf 'drakkar:*\n' | chpasswd -e \
    && systemctl enable ssh.service
COPY sshd_config /etc/ssh/sshd_config
RUN printf 'UsePAM yes\n' >>/etc/ssh/sshd_config
COPY install-host.sh /usr/local/bin/
COPY drakkar-host /tmp/drakkar-host
RUN chmod 755 /usr/local/bin/install-host.sh && /usr/local/bin/install-host.sh
EXPOSE 22
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
