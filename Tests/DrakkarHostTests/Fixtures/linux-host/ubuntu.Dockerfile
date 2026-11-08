# The same server as alpine.Dockerfile on Ubuntu, with glibc.
FROM ubuntu:24.04
RUN apt-get update \
    && apt-get install -y --no-install-recommends openssh-server \
    && rm -rf /var/lib/apt/lists/* \
    && useradd -m -s /bin/sh drakkar
COPY sshd_config /etc/ssh/sshd_config
COPY entrypoint.sh install-host.sh /usr/local/bin/
COPY drakkar-host /tmp/drakkar-host
RUN chmod 755 /usr/local/bin/entrypoint.sh /usr/local/bin/install-host.sh && /usr/local/bin/install-host.sh
EXPOSE 22
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
