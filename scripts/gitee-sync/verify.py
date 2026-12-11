#!/usr/bin/env python3
"""读回 GitCode 上的 gitee-feed，校验它确实是我们重签过的那份。

走 GitCode contents API 而不是 raw.gitcode.com：后者对外国 IP 回 403，
而 CI runner 在境外，只有 API 能用来做这段复核（国内用户读 raw 不受影响）。

需要环境变量 GITCODE_TOKEN；可选 GITCODE_OWNER / GITCODE_REPO / GITCODE_REF。
"""
import base64
import json
import os
import sys
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "terminal"))
from strata_control import signing  # noqa: E402

OWNER = os.environ.get("GITCODE_OWNER", "introspectDaily")
REPO = os.environ.get("GITCODE_REPO", "Strata")
REF = os.environ.get("GITCODE_REF", "gitee_sync")
TOKEN = os.environ["GITCODE_TOKEN"]


def fetch(path: str) -> bytes:
    query = urllib.parse.urlencode({"ref": REF, "access_token": TOKEN})
    url = f"https://api.gitcode.com/api/v5/repos/{OWNER}/{REPO}/contents/{path}?{query}"
    with urllib.request.urlopen(url, timeout=60) as r:
        body = json.load(r)
    content = body.get("content")
    if content is None:
        sys.exit(f"{path}: contents API 没有 content 字段（{list(body)[:6]}）")
    return base64.b64decode(content)


def main() -> None:
    feed_name = "strata-feed.json"
    payload = fetch(f"gitee-feed/{feed_name}")
    sig = json.loads(fetch(f"gitee-feed/{feed_name}.sig"))

    keys = json.loads((ROOT / "terminal/strata_control/update_keys.json").read_text())
    trusted = {e["key_id"]: base64.b64decode(e["public"]) for e in keys["keys"]}

    key_id = signing.verify_bytes(trusted, payload, sig)
    print(f"GitCode 上的 {feed_name}: {len(payload)} 字节，签名有效（key_id={key_id}）")

    text = payload.decode("utf-8")
    stragglers = text.count("https://github.com/Niko1221/Strata/releases")
    if stragglers:
        sys.exit(f"feed 里还有 {stragglers} 处指向 GitHub 的下载地址")
    print(f"下载地址全部指向 GitCode（{text.count('https://gitcode.com/' + OWNER + '/' + REPO)} 处）")


if __name__ == "__main__":
    main()
