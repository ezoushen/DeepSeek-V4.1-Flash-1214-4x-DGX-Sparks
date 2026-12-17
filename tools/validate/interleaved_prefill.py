#!/usr/bin/env python3
"""Check that a late short stream finishes before two cold ~170K prompts start decoding.

Run on an idle ring with at least three slots. Uses client.py's API_URL and auth.
"""
import json
import os
import secrets
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from threading import Event

from client import URL, open_url, prose


def ask(prompt, marker, opened=None):
    body = {"model": os.environ.get("MODEL", "deepseek-v4.1-flash"),
            "messages": [{"role": "user", "content": prompt}],
            "reasoning_effort": "none", "temperature": 0, "max_tokens": 64,
            "stream": True, "stream_options": {"include_usage": True}}
    req = urllib.request.Request(URL, json.dumps(body).encode(), {"Content-Type": "application/json"})
    first, answer, tokens, done = None, "", 0, 0
    with open_url(req, 180) as response:
        if opened is not None:
            opened.set()
        for line in response:
            if not line.startswith(b"data:"):
                continue
            data = line[5:].strip()
            if data == b"[DONE]":
                done += 1
                continue
            frame = json.loads(data)
            if "error" in frame:
                raise RuntimeError(frame["error"])
            if frame.get("usage"):
                tokens = frame["usage"]["prompt_tokens"]
            for choice in frame.get("choices", []):
                text = choice["delta"].get("content")
                if text:
                    first = first or time.monotonic()
                    answer += text
    if done != 1 or marker not in answer:
        raise RuntimeError(f"Expected {marker} and one stream terminator, got {answer!r}, {done}")
    return first, tokens


def main():
    jobs = []
    for _ in range(2):
        marker = secrets.token_hex(4)
        text = prose(210_000, secrets.randbits(64))
        mid = text.index(". ", len(text) // 2) + 2
        prompt = text[:mid] + f"The reference code is {marker}. " + text[mid:]
        jobs.append((prompt + "\nWhat is the reference code? Reply with the code only.", marker))
    with ThreadPoolExecutor(2) as pool:
        opened = [Event() for _ in jobs]
        reads = [pool.submit(ask, *job, ready) for job, ready in zip(jobs, opened)]
        if not all(ready.wait(30) for ready in opened):
            raise RuntimeError("Both long streams must open before the short request")
        ask("Reply with exactly SHORT_OK.", "SHORT_OK")
        end = time.monotonic()
        for read in reads:
            first, tokens = read.result()
            if tokens < 150_000 or first <= end:
                raise RuntimeError(f"Expected a long prefill still in progress, got {tokens} tokens, gap {first-end:.2f}s")
            print(f"Short request finished before the first token of the {tokens}-token prompt")


if __name__ == "__main__":
    main()
