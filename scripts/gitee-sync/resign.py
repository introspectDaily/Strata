#!/usr/bin/env python3
"""用镜像签名密钥对重写后的更新 feed 重签，生成 <feed>.sig。

私钥来自环境变量 GITEE_FEED_SIGNING_KEY（signing.generate_key() 的完整输出，含 seed），
只存在于 GitHub Actions Secret 中，绝不写入仓库。公钥已加入
terminal/strata_control/update_keys.json，因此国内机器上的 Strata 会信任重签后的 feed。

用法：GITEE_FEED_SIGNING_KEY='{"alg":...,"seed":...}' python3 resign.py <feed.json>
"""
import json
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "terminal"))
from strata_control import signing  # noqa: E402


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    feed = Path(sys.argv[1])
    key = json.loads(os.environ["GITEE_FEED_SIGNING_KEY"])
    payload = feed.read_bytes()
    sig = signing.sign_bytes(key, payload)
    Path(str(feed) + ".sig").write_text(json.dumps(sig), encoding="utf-8")
    print(f"signed {feed.name} with mirror key {sig['key_id']}")


if __name__ == "__main__":
    main()
