# A clean server for the tests of installing drakkar-host from the Mac: sshd and the user drakkar, nothing of Drakkar's,
# and no ssh client, as Alpine comes. alpine:3.24, ALPINE_IMAGE of Scripts/pins.env.
FROM alpine:3.24@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf
RUN apk add --no-cache openssh-server && adduser -D -s /bin/sh drakkar
COPY sshd_config /etc/ssh/sshd_config
COPY entrypoint.sh /entrypoint.sh
RUN chmod 755 /entrypoint.sh
EXPOSE 22
ENTRYPOINT ["/entrypoint.sh"]
