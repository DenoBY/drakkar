#!/bin/sh
# Installs /tmp/drakkar-host for the user drakkar as a Mac does: ~/.drakkar-host/bin/<build>/drakkar-host, the
# build being the one `drakkar-host version` reports.
set -eu
build=$(/tmp/drakkar-host version | sed -n 's/.*"build":"\([^"]*\)".*/\1/p')
[ -n "$build" ]
folder=/home/drakkar/.drakkar-host
install -d -m 700 "$folder" "$folder/bin" "$folder/bin/$build"
install -m 755 /tmp/drakkar-host "$folder/bin/$build/drakkar-host"
chown -R drakkar:drakkar "$folder"
rm /tmp/drakkar-host
