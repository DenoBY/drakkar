# A Linux server for tests and scenarios: sshd, curl for the hook endpoint, git with the tests' identity for every
# home and ssh for its remotes, the user drakkar, and drakkar-host where a Mac installs it, ~/.drakkar-host/bin/<build>/drakkar-host. The
# context holds this folder and drakkar-host, a static build for the image's CPU (Scripts/build_host.sh).
# alpine:3.24, ALPINE_IMAGE of Scripts/pins.env.
FROM alpine:3.24@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf
RUN apk add --no-cache curl git openssh-client openssh-server \
    && git config --system user.name "Test Author" && git config --system user.email author@example.com \
    && adduser -D -s /bin/sh drakkar
COPY sshd_config /etc/ssh/sshd_config
COPY entrypoint.sh install-host.sh /usr/local/bin/
COPY drakkar-host /tmp/drakkar-host
RUN chmod 755 /usr/local/bin/entrypoint.sh /usr/local/bin/install-host.sh && /usr/local/bin/install-host.sh
EXPOSE 22
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
