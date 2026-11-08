# A server for DrakkarRemote's integration tests: sshd, a user with a key and a password, and a
# stand-in for `drakkar-host proxy --stdio` that speaks the protocol's frames.
FROM alpine:3.24
RUN apk add --no-cache openssh-server python3 \
    && adduser -D -s /bin/sh drakkar \
    && mkdir -p /home/drakkar/.ssh && chmod 700 /home/drakkar/.ssh && chown drakkar:drakkar /home/drakkar/.ssh
COPY sshd_config /etc/ssh/sshd_config
COPY fake-drakkar-host.py /usr/local/bin/fake-drakkar-host
COPY entrypoint.sh /entrypoint.sh
RUN chmod 755 /usr/local/bin/fake-drakkar-host /entrypoint.sh
EXPOSE 22
ENTRYPOINT ["/entrypoint.sh"]
