#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""SSH readiness poll used by board_sim's alpine boot phase."""
import socket
import subprocess
import time


def wait_ssh(port, key, deadline, qemu_log):
    """Poll for SSH login; also accept the bootstrap serial markers."""
    while time.time() < deadline:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=2):
                r = subprocess.run(
                    ["ssh", "-i", key, "-p", str(port),
                     "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=no",
                     "-o", "UserKnownHostsFile=/dev/null", "-o",
                     "ConnectTimeout=5", "-o", "LogLevel=ERROR",
                     "root@127.0.0.1", "echo BOARD_SIM_SSH_OK"],
                    capture_output=True, text=True, timeout=20)
                if "BOARD_SIM_SSH_OK" in r.stdout:
                    return True
        except OSError:
            pass
        # early success: the bootstrap already kexeced and stage-2 is up
        try:
            with open(qemu_log, errors="replace") as f:
                txt = f.read()
            if "kexec load ok, starting kernel" in txt:
                # keep waiting for SSH; the handoff alone is not the goal
                pass
        except FileNotFoundError:
            pass
        time.sleep(3)
    return False
