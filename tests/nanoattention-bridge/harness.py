#!/usr/bin/python3
"""A local MCP peer. Each scenario runs in its own empty folder."""
import json
import os
from pathlib import Path
import signal
import sys
import time

signal.alarm(15)
assert sys.argv[1:] == ["mcp"]
assert not {"HARNESS_CHAT_ID", "HARNESS_DEVICE_ID", "HARNESS_IPC_TOKEN", "HARNESS_IPC_PORT",
            "NANOATTENTION_API_KEY"}.intersection(os.environ)
mode = Path.cwd().name
model = "nanoattention/flint"
chat = "87634065-bdfa-491a-8db0-8f9c4dfc579a"
ready = False
waits = 0

for line in sys.stdin:
    req = json.loads(line)
    assert req["jsonrpc"] == "2.0"
    method = req["method"]
    if method == "initialize":
        result = {"protocolVersion": req["params"]["protocolVersion"],
                  "capabilities": {"tools": {}}, "serverInfo": {"name": "harness", "version": "1"}}
    elif method == "notifications/initialized":
        assert "id" not in req
        ready = True
        continue
    else:
        assert ready and method == "tools/call"
        name, args = req["params"]["name"], req["params"]["arguments"]
        with open("calls", "a") as record:
            print(name, file=record)
        if name == "list_models":
            assert args == {"harness": "graff"}
            ids = ["cloud/flint", "nanoattention/", "nanoattention/inkling-2-mini",
                   "other/nanoattention/flint", "nanoattention/flint/extra"]
            if not Path("stopped").exists():
                ids.extend([model, model])
            data = {"harness": "graff", "models": [{"id": key, "label": "Flint"} for key in ids]}
        elif name == "create_chat":
            assert args["model"] == model and args["harness"] == "graff"
            assert args["sandbox"] == "read-only" and args["wait"] is False
            assert args["title"].strip() and Path(args["cwd"]).samefile(".")
            assert args["prompt"] == "A synthetic\nrequest 💬"
            assert not {"project", "device", "parent"}.intersection(args)
            if mode == "cancel-create":
                while not Path("release").exists():
                    time.sleep(.01)
            data = {"harness": "graff", "model": model, "chatId": chat}
        elif name == "wait_for_turn":
            assert args["chat"] == chat
            waits += 1
            if mode in ("cancel-wait", "timeout"):
                continue  # still available for a concurrent interrupt
            turn = {"outcome": "completed", "replies": [{"role": "assistant", "text": "Sunday Miles"}]}
            if mode == "invalid":
                turn = {"outcome": "errored", "replies": [{"role": "assistant", "text": "sentinel"}]}
            if mode == "late" and waits == 1:
                turn["replies"] = []  # the host has not picked up the new chat yet
            if mode == "long":
                turn["repliesTruncated"] = True
                turn["replies"] = [{"id": "answer1", "role": "assistant", "text": "…Miles"}]
            data = {"chatId": chat, "turn": turn}
            if mode == "mismatch":
                data["chatId"] = "ad6c4f8c-2af8-4c66-a3c5-94feb5532378"
        elif name == "read_chat":
            assert mode == "long" and args["chat"] == chat
            assert args["include_tools"] is False and args["include_reasoning"] is False
            data = {"chatId": chat, "messages": [
                {"id": "unrelated", "role": "assistant", "text": "Ignore me"},
                {"id": "answer1", "role": "assistant", "text": "Sunday Miles"},
            ]}
        else:
            assert name == "interrupt_chat" and args["chat"] == chat
            data = {"chatId": chat}
            Path("interrupted").touch()
        result = {"structuredContent": data, "isError": False}
        if mode == "rejected" and name == "create_chat":
            print("sentinel", file=sys.stderr)
            result = {"isError": True, "content": [{"type": "text", "text": "sentinel"}]}
    print(json.dumps({"jsonrpc": "2.0", "id": req["id"], "result": result}), flush=True)
