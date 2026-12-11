"""CLI mínima: mostra os deploys configurados e o endpoint OpenAI-alvo."""

from __future__ import annotations

import argparse
import os

DEPLOYS = {
    "qwen38-27b": "vLLM 0.33 + DFlash2, TP=2 (porta 18020)",
    "qwen4-35b": "vLLM >=0.36 + MTP nativo, TP=2 (porta 18020)",
}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="qwen-serve", description=__doc__)
    parser.add_argument("--endpoint", action="store_true", help="imprime o base URL em uso")
    args = parser.parse_args(argv)

    if args.endpoint:
        print(os.environ.get("OPENAI_BASE_URL", "http://127.0.0.1:18020/v1"))
        return 0

    for name, desc in DEPLOYS.items():
        print(f"{name:12s} {desc}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
