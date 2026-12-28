# The server of the scenarios that connect one (Scripts/scenario_server.sh): alpine.Dockerfile without drakkar-host,
# which the scenario's app installs itself, and without curl, so Claude Code's install fails at once instead of
# downloading: the scenarios sign no one in to Claude.
FROM alpine:3.24@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf AS server
RUN apk add --no-cache git openssh-client openssh-server \
    && git config --system user.name "Test Author" && git config --system user.email author@example.com \
    && adduser -D -s /bin/sh drakkar
COPY sshd_config /etc/ssh/sshd_config
COPY entrypoint.sh /usr/local/bin/
RUN chmod 755 /usr/local/bin/entrypoint.sh
EXPOSE 22
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]

# The server of a scenario whose agents work there: what Codex's tabs run with, and python3 for its stand-in.
FROM server AS agents
RUN apk add --no-cache bash bubblewrap curl python3 socat
# With curl the host would download the newest Claude Code, signed out, over the stand-in the scenario planted.
RUN echo 'SetEnv DRAKKAR_HOST_NO_AGENT_UPDATES=1' >>/etc/ssh/sshd_config
