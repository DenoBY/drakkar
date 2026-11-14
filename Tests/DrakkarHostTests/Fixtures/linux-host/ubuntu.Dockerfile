# The same server as alpine.Dockerfile on Ubuntu, with glibc, and tc for the tests that shape its link (netem).
# ubuntu:24.04, UBUNTU_IMAGE of Scripts/pins.env.
FROM ubuntu:24.04@sha256:fe81560990fae86dc4743202b2cb4d3df98d0bcf949173cecef15ce1127ef852
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl git iproute2 openssh-server \
    && git config --system user.name "Test Author" && git config --system user.email author@example.com \
    && rm -rf /var/lib/apt/lists/* \
    && useradd -m -s /bin/sh drakkar
COPY sshd_config /etc/ssh/sshd_config
COPY entrypoint.sh install-host.sh /usr/local/bin/
COPY drakkar-host /tmp/drakkar-host
RUN chmod 755 /usr/local/bin/entrypoint.sh /usr/local/bin/install-host.sh && /usr/local/bin/install-host.sh
EXPOSE 22
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
