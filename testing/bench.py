#!/usr/bin/env python3
"""Small concurrent streaming benchmark for a vLLM OpenAI endpoint.

Measures per-request TTFT, decode tok/s (from usage.completion_tokens) and wall
time for N concurrent chat completions. Uses only the standard library.
"""
import argparse
import http.client
import json
import random
import threading
import time
import urllib.parse


def make_prompt(chars, seed):
    rnd = random.Random(seed)
    alphabet = ("abcdefghijklmnopqrstuvwxyz "
                "0123456789.,;:!?()-_/")
    body = "".join(rnd.choice(alphabet) for _ in range(chars))
    return ("Read the following text and answer with one short sentence.\n\n"
            + body + "\n\nWhat is this text about?")


def one_request(host, port, model, prompt, max_tokens, out, idx):
    payload = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "max_tokens": max_tokens,
        "temperature": 0.0,
        "stream": True,
        "stream_options": {"include_usage": True},
        # The production template turns thinking on; without this the first
        # visible content arrives only after the whole reasoning pass, which
        # makes TTFT measure the thinking budget instead of prefill.
        "chat_template_kwargs": {"enable_thinking": False},
    }
    body = json.dumps(payload).encode()
    conn = http.client.HTTPConnection(host, port, timeout=1200)
    t0 = time.time()
    ttft = None
    completion_tokens = None
    prompt_tokens = None
    text_chars = 0
    try:
        conn.request("POST", "/v1/chat/completions", body=body,
                     headers={"Content-Type": "application/json"})
        resp = conn.getresponse()
        if resp.status != 200:
            err = resp.read(500).decode(errors="replace")
            out[idx] = {"ok": False, "status": resp.status, "error": err}
            return
        while True:
            line = resp.readline()
            if not line:
                break
            line = line.strip()
            if not line.startswith(b"data: "):
                continue
            data = line[6:]
            if data == b"[DONE]":
                break
            try:
                obj = json.loads(data)
            except json.JSONDecodeError:
                continue
            if obj.get("usage"):
                completion_tokens = obj["usage"].get("completion_tokens")
                prompt_tokens = obj["usage"].get("prompt_tokens")
            for choice in obj.get("choices", []):
                delta = choice.get("delta") or {}
                chunk = delta.get("content") or ""
                if chunk:
                    if ttft is None:
                        ttft = time.time() - t0
                    text_chars += len(chunk)
        t1 = time.time()
        out[idx] = {
            "ok": True,
            "ttft_s": round(ttft, 3) if ttft is not None else None,
            "wall_s": round(t1 - t0, 3),
            "completion_tokens": completion_tokens,
            "prompt_tokens": prompt_tokens,
            "text_chars": text_chars,
            "decode_tok_s": (round(completion_tokens / (t1 - t0 - ttft), 2)
                             if completion_tokens and ttft is not None
                             and (t1 - t0 - ttft) > 0 else None),
        }
    except Exception as exc:  # noqa: BLE001
        out[idx] = {"ok": False, "error": repr(exc)}
    finally:
        conn.close()


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--url", default="http://127.0.0.1:18021")
    p.add_argument("--model", default="qwen3.8-27b")
    p.add_argument("--prompt-chars", type=int, default=40000)
    p.add_argument("--max-tokens", type=int, default=128)
    p.add_argument("--concurrency", type=int, default=1)
    p.add_argument("--label", default="run")
    args = p.parse_args()

    u = urllib.parse.urlparse(args.url)
    host = u.hostname or "127.0.0.1"
    port = u.port or 80

    prompts = [make_prompt(args.prompt_chars, i + 1)
               for i in range(args.concurrency)]
    out = [None] * args.concurrency
    threads = [threading.Thread(target=one_request,
                                args=(host, port, args.model, prompts[i],
                                      args.max_tokens, out, i))
               for i in range(args.concurrency)]
    t0 = time.time()
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    wall = time.time() - t0

    print(json.dumps({
        "label": args.label,
        "concurrency": args.concurrency,
        "prompt_chars": args.prompt_chars,
        "max_tokens": args.max_tokens,
        "wall_s": round(wall, 3),
        "requests": out,
        "aggregate_completion_tokens": sum(
            (r or {}).get("completion_tokens") or 0 for r in out),
        "aggregate_tok_s": round(sum(
            (r or {}).get("completion_tokens") or 0 for r in out) / wall, 2),
    }, indent=2))
    if any(not (r and r.get("ok")) for r in out):
        raise SystemExit(2)


if __name__ == "__main__":
    main()
