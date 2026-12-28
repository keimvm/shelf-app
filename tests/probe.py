"""Readiness and shutdown for test programs that wait for a reply on stdin."""
from contextlib import contextmanager
import os
import select
import signal
import subprocess
import time


def read_report(pipe, marker=None, timeout=60):
    """Wait for a complete line, including when the child stops halfway through a write."""
    deadline = time.monotonic() + timeout
    data = bytearray()
    while True:
        left = deadline - time.monotonic()
        if left <= 0 or not select.select([pipe], [], [], left)[0]:
            raise TimeoutError(f"検証用アプリの応答が {timeout} 秒以内に届きませんでした")
        block = os.read(pipe.fileno(), 8192)
        if not block:
            raise RuntimeError("応答の途中で検証用アプリが終了しました")
        data.extend(block)
        if (b"\n" in data if marker is None else marker in data.splitlines(keepends=True)):
            return data.decode()


@contextmanager
def paused_probe(*command, crash=False, env=None, timeout=60):
    """The first line means the test can inspect the app's state before a normal or forced quit."""
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env) as child:
        try:
            yield child, read_report(child.stdout, timeout=timeout)
            if crash:
                child.kill()
            output, _ = child.communicate(None if crash else b"\n", timeout=30)
            if output:
                print(output.decode().strip())
            if child.returncode != (-signal.SIGKILL if crash else 0):
                raise RuntimeError(f"{command[:2]} が終了コード {child.returncode} で終わりました")
        finally:
            if child.poll() is None:
                child.kill()
