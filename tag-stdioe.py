#!/usr/bin/env python3
"""
tag-stdioe.py - real-time O:/E: tagging for a CLI command's stdout and stderr streams.
"""

import queue
import subprocess
import sys
import threading


def tag_line(prefix: str, line: str) -> str:
  """prefix a tag (O:/E:) to the line"""
  return f"{prefix}: {line}"


def stream_reader(stream, prefix: str, q: queue.Queue):
  """Read lines from a stream and put them into the queue."""
  try:
    for line in iter(stream.readline, ""):
      q.put((prefix, line))
  finally:
    q.put((prefix, None))  # EOF 신호


def main():
  if len(sys.argv) < 2:
    print("Usage: tag-stdioe.py <command> [args...]", file=sys.stderr)
    sys.exit(1)

  cmd = " ".join(sys.argv[1:])
  print(f"Running: {cmd}", file=sys.stderr)

  proc = subprocess.Popen(
      cmd,
      shell=True,
      stdin=subprocess.PIPE,
      stdout=subprocess.PIPE,
      stderr=subprocess.PIPE,
      text=True,
      encoding="utf-8",
      errors="replace",  # UTF-8이 아닌 바이트(cp949 등)가 나와도 에러 없이 처리
      bufsize=1,
  )

  if proc.stdin:
    proc.stdin.close()

  q = queue.Queue()

  threads = [
      threading.Thread(
          target=stream_reader, args=(proc.stdout, "O", q), daemon=True
      ),
      threading.Thread(
          target=stream_reader, args=(proc.stderr, "E", q), daemon=True
      ),
  ]

  for t in threads:
    t.start()

  active_streams = 2
  while active_streams > 0:
    try:
      prefix, line = q.get(timeout=0.5)
      if line is None:
        active_streams -= 1
      else:
        print(tag_line(prefix, line), end="", flush=True)
    except queue.Empty:
      if proc.poll() is not None and q.empty():
        break

  return_code = proc.wait()
  print(f"Finished with exit code: {return_code}", file=sys.stderr)


if __name__ == "__main__":
  main()

