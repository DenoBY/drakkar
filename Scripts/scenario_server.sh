#!/bin/sh
# The Linux server of a scenario that connects one (Scripts/scenarios.sh): a container of
# Tests/DrakkarHostTests/Fixtures/linux-host/scenario.Dockerfile with sshd on a port of 127.0.0.1, whose user drakkar
# signs in with a key pair made for it, and the ssh config the scenario's app reads instead of ~/.ssh/config
# (DRAKKAR_SSH_CONFIG). Nothing of the user's ~/.ssh, agent or known_hosts is read or written.
#
# Usage: Scripts/scenario_server.sh start <folder> <owner pid> [<stage of the Dockerfile>]
#            makes the key pair in <folder>, starts the container and waits for its sshd, then writes
#            <folder>/ssh_config (Host dev-1), <folder>/host_key.pub (the server's host key) and
#            <folder>/container; the app's ssh keeps the host key it trusts in <folder>/known_hosts
#        Scripts/scenario_server.sh stop <folder>
#            removes the container, its image and the folder
#
# A container per scenario: its home folder, host key and drakkar-host start fresh, and nothing of one scenario
# reaches the next. Container and image carry the owner's pid: start removes those whose owner is gone.
set -eu
cd "$(dirname "$0")/.."

label=dev.drakkar.scenarios=server
owner_key=dev.drakkar.scenarios.owner
docker=$(command -v docker || true)
[ -n "$docker" ] || docker=/Applications/Docker.app/Contents/Resources/bin/docker

# Removes the containers and images of runs whose owner is gone.
remove_leftovers() {
    for id in $("$docker" ps -aq --filter "label=$label"); do
        owner_gone "$id" && "$docker" rm -f "$id" >/dev/null 2>&1
    done
    for id in $("$docker" images -q --filter "label=$label"); do
        owner_gone "$id" && "$docker" rmi -f "$id" >/dev/null 2>&1
    done
    return 0
}

# Whether the run that made the container or image `$1` is gone.
owner_gone() {
    pid=$("$docker" inspect --format "{{index .Config.Labels \"$owner_key\"}}" "$1" 2>/dev/null || true)
    case $pid in '' | *[!0-9]*) return 1 ;; esac
    ! kill -0 "$pid" 2>/dev/null
}

start() {
    folder=$1
    owner=$2
    stage=$3
    if ! "$docker" info --format '{{.ServerVersion}}' >/dev/null 2>&1; then
        echo "Docker does not run: the scenario's server cannot start." >&2
        exit 1
    fi
    remove_leftovers
    ssh-keygen -q -t ed25519 -N '' -C drakkar-scenario -f "$folder/id_ed25519"
    # A proxy of this Mac goes in by name only; Docker keeps build arguments out of the image.
    proxies=""
    for name in HTTPS_PROXY HTTP_PROXY NO_PROXY https_proxy http_proxy no_proxy; do
        if env | grep -q "^$name="; then proxies="$proxies --build-arg $name"; fi
    done
    # shellcheck disable=SC2086 # one flag and name a word
    image=$("$docker" build -q --label "$label" --label "$owner_key=$owner" $proxies \
        --target "$stage" \
        -f Tests/DrakkarHostTests/Fixtures/linux-host/scenario.Dockerfile Tests/DrakkarHostTests/Fixtures/linux-host)
    printf '%s\n' "$image" >"$folder/image"
    # Named as its Host in the config: a shell's prompt shows dev-1, not the container's id.
    container=$("$docker" run -d --rm --hostname dev-1 --label "$label" --label "$owner_key=$owner" -p 127.0.0.1::22 \
        -e AUTHORIZED_KEY="$(cat "$folder/id_ed25519.pub")" "$image")
    printf '%s\n' "$container" >"$folder/container"
    # The entrypoint makes the host key, then becomes sshd.
    tries=0
    until "$docker" exec "$container" sh -c 'test "$(cat /proc/1/comm)" = sshd' 2>/dev/null; do
        tries=$((tries + 1))
        if [ "$tries" -ge 100 ]; then
            echo "The server's sshd did not start:" >&2
            "$docker" logs "$container" >&2 || true
            exit 1
        fi
        sleep 0.2
    done
    "$docker" exec "$container" cat /etc/ssh/ssh_host_ed25519_key.pub >"$folder/host_key.pub"
    port=$("$docker" port "$container" 22/tcp | sed -n '1s/.*://p')
    case $port in '' | *[!0-9]*)
        echo "No ssh port of the server: $("$docker" port "$container" 22/tcp)" >&2
        exit 1
        ;;
    esac
    # Asks for the host key the first time, as for a server the user never reached: the app's card answers.
    cat >"$folder/ssh_config" <<CONFIG
# The scenario's server, written by Scripts/scenario_server.sh; ssh reads only this file (-F).
Host dev-1
  HostName 127.0.0.1
  Port $port
  User drakkar
  IdentityFile "$folder/id_ed25519"
  IdentitiesOnly yes
  IdentityAgent none
  UserKnownHostsFile "$folder/known_hosts"
  GlobalKnownHostsFile /dev/null
  StrictHostKeyChecking ask
  UpdateHostKeys no
  LogLevel ERROR
CONFIG
    echo "Server dev-1: drakkar@127.0.0.1:$port, container $(printf '%.12s' "$container")"
}

stop() {
    folder=$1
    if [ -f "$folder/container" ]; then "$docker" rm -f "$(cat "$folder/container")" >/dev/null 2>&1 || true; fi
    # Another run's container may use the same image: Docker keeps it then.
    if [ -f "$folder/image" ]; then "$docker" rmi "$(cat "$folder/image")" >/dev/null 2>&1 || true; fi
    # Only what start and the scenario's ssh write: a folder holding anything else stays.
    for file in id_ed25519 id_ed25519.pub ssh_config host_key.pub known_hosts known_hosts.old probe_known_hosts \
        container image; do
        rm -f "$folder/$file"
    done
    rmdir "$folder" 2>/dev/null || true
}

case ${1:-} in
start)
    [ $# -eq 3 ] || [ $# -eq 4 ] || { echo "Usage: $0 start <folder> <owner pid> [<stage>]" >&2 && exit 64; }
    start "$2" "$3" "${4:-server}"
    ;;
stop)
    [ $# -eq 2 ] || { echo "Usage: $0 stop <folder>" >&2 && exit 64; }
    stop "$2"
    ;;
*)
    echo "Usage: $0 start <folder> <owner pid> [<stage>] | stop <folder>" >&2
    exit 64
    ;;
esac
