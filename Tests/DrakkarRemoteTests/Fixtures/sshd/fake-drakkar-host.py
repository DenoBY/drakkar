#!/usr/bin/env python3
"""A stand-in for `drakkar-host proxy --stdio` in DrakkarRemote's tests.

It speaks the protocol's frames on stdin and stdout (u32 big-endian length of kind and payload,
u8 kind, payload) and answers: host.initialize, test.echo (returns its params), test.exit (answers,
then exits), test.silence (stops answering, PINGs included). PING gets PONG; CREDIT and DATA are
ignored. Usage: fake-drakkar-host <build> <host id>.
"""
import json
import os
import struct
import sys
import time
import uuid

RPC, DATA, CREDIT, PING, PONG = 1, 2, 3, 4, 5

build = sys.argv[1] if len(sys.argv) > 1 else "100"
host_id = sys.argv[2] if len(sys.argv) > 2 else "fixture-host"
# Each start is a new run: it remembers no requestKey results of an earlier one.
run_id = str(uuid.uuid4())
stdin = sys.stdin.buffer
stdout = sys.stdout.buffer


def read_exactly(count):
    data = b""
    while len(data) < count:
        chunk = stdin.read(count - len(data))
        if not chunk:
            sys.exit(0)
        data += chunk
    return data


def send(kind, payload):
    stdout.write(struct.pack(">IB", len(payload) + 1, kind) + payload)
    stdout.flush()


def reply(request_id, result):
    send(RPC, json.dumps({"jsonrpc": "2.0", "id": request_id, "result": result}).encode())


while True:
    length, kind = struct.unpack(">IB", read_exactly(5))
    payload = read_exactly(length - 1)
    if kind == PING:
        send(PONG, payload)
        continue
    if kind != RPC:
        continue
    message = json.loads(payload)
    if "id" not in message or "method" not in message:
        continue
    method, request_id = message["method"], message["id"]
    if method == "host.initialize":
        reply(request_id, {
            "hostId": host_id,
            "build": build,
            "protocolVersion": 1,
            "capabilities": [],
            "os": "linux",
            "arch": os.uname().machine,
            "hostTime": int(time.time() * 1000),
            "runId": run_id,
        })
    elif method == "test.echo":
        reply(request_id, message.get("params"))
    elif method == "test.exit":
        reply(request_id, message.get("params"))
        sys.exit(0)
    elif method == "test.silence":
        while True:
            time.sleep(3600)
    else:
        error = {"code": -32601, "message": method}
        send(RPC, json.dumps({"jsonrpc": "2.0", "id": request_id, "error": error}).encode())
