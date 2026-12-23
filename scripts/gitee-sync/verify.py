#!/usr/bin/env python3
"""读回 GitCode 上的 gitee-feed 和 release 附件，校验它们确实是我们重签过的那份。

走 GitCode API 而不是 raw.gitcode.com：后者对外国 IP 回 403，且不提供 .sig 文件
（“暂不支持预览”），CI runner 在境外，只有 API 能用来做这段复核（国内用户读 raw 不受影响）。

需要环境变量 GITCODE_TOKEN；可选 GITCODE_OWNER / GITCODE_REPO / GITCODE_REF /
GITCODE_RELEASE_TAG（缺省读 scripts/gitee-sync/state.json 的 last_tag）。
"""
import base64
import hashlib
import json
import os
import sys
import urllib.error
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


def release_assets(tag: str) -> dict:
    """{附件名: digest}，来自 releases/tags/<tag> 的 assets 列表。"""
    query = urllib.parse.urlencode({"access_token": TOKEN})
    url = f"https://api.gitcode.com/api/v5/repos/{OWNER}/{REPO}/releases/tags/{urllib.parse.quote(tag)}?{query}"
    try:
        with urllib.request.urlopen(url, timeout=60) as r:
            body = json.load(r)
    except urllib.error.HTTPError as exc:
        sys.exit(f"release {tag}: 读不到（HTTP {exc.code}）")
    return {a["name"]: (a.get("digest") or "") for a in (body.get("assets") or [])}


def check_release(tag: str) -> None:
    """release 里的 feed 附件必须是重写重签版（digest 与仓库 gitee-feed/ 一致）。
    国内客户端的 STRATA_UPDATE_FEED 指向 release 目录：feed 里的包地址是相对路径，
    只有和安装包同目录才能解析；.sig 也只有 release 下载通道放行。"""
    assets = release_assets(tag)
    checked = 0
    for p in sorted((ROOT / "gitee-feed").glob("strata-feed*")):
        local = "sha256:" + hashlib.sha256(p.read_bytes()).hexdigest()
        remote = assets.get(p.name)
        if remote is None:
            sys.exit(f"release {tag} 缺附件 {p.name}（同步脚本应已上传重写版）")
        if remote != local:
            sys.exit(f"release {tag} 的 {p.name} 不是重写版（digest 不一致：{remote}）")
        checked += 1
    print(f"release {tag}: {checked} 个 feed 附件均为重写版（digest 与 gitee-feed/ 一致）")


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

    tag = os.environ.get("GITCODE_RELEASE_TAG") or json.loads(
        (ROOT / "scripts/gitee-sync/state.json").read_text(encoding="utf-8"))["last_tag"]
    check_release(tag)


if __name__ == "__main__":
    main()
