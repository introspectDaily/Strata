# gitee-sync — Strata 的 GitCode 国内镜像

把上游 [`Niko1221/Strata`](https://github.com/Niko1221/Strata) 的 release 文件同步到
[`gitcode.com/introspectDaily/Strata`](https://gitcode.com/introspectDaily/Strata)，
并把国内用户的默认下载入口指向 GitCode。**本目录及 `gitee_sync` 分支上的所有改动都不进 `main`，
不影响对上游的 PR。**

## 它做什么

由 [`.github/workflows/gitee-sync.yml`](../../.github/workflows/gitee-sync.yml) 驱动
（每天定时 `schedule`、push 到 `gitee_sync` 分支，或手动 `workflow_dispatch`）。
GitHub 的 `schedule` 只跑**默认分支**上的 workflow，所以 fork 的默认分支设成了
`gitee_sync`；`main` 保持与上游逐字节一致（不影响向上游提 PR）。

0. **快进 fork 的 `main`**：把 `Niko1221/Strata:main` 快进推到 fork 的 `main`；
   快进不了（fork 有独立提交或有分支保护）就告警跳过，不影响后面的同步。
1. **镜像 release 资产**：上游每个 release 的全部附件（安装包、引擎包、control 包、feed 等）
   逐个下载后经 GitCode API 上传到对应 tag 的 release，已存在的跳过。另外 feed 里引用的
   **旧 tag 资产**（历史引擎/模型包）也按引用逐个补镜像，不整包同步旧 release。
2. **重写更新 feed 并重签**：下载 `strata-feed.json`（及 aarch64 版），把里面所有
   `github.com/Niko1221/Strata/releases/latest/download/…` 地址替换为
   `gitcode.com/introspectDaily/Strata/releases/download/<tag>/…`，用**镜像签名密钥**
   （Ed25519，公钥已加入 `terminal/strata_control/update_keys.json`）重签，
   结果提交到本仓库 `gitee-feed/` 目录。国内机器经
   `https://raw.gitcode.com/introspectDaily/Strata/raw/gitee_sync/gitee-feed/strata-feed.json`
   读取（`update_cmd.DEFAULT_FEED` 已指向此处）。
3. **推进固定版本号**：`install.sh` / `install.ps1` / `make_local_feed.py` 里固定的
   release 目录地址自动更新为最新同步的 tag。
4. **回推 GitCode**：分支与 `main` 都推送到 GitCode 仓库，国内可直接 clone。

## 密钥约定（重要）

| 密钥 | 存放位置 | 说明 |
|---|---|---|
| `GITCODE_API_TOKEN` | GitHub Actions Secret | GitCode personal access token，**绝不写入仓库/日志** |
| `GITEE_FEED_SIGNING_KEY` | GitHub Actions Secret | feed 重签私钥（含 seed）；公钥在 `update_keys.json` |

`sync.sh` 通过 curl 配置文件传递 token，避免出现在进程参数列表里。

## 本地运行

```sh
GH_TOKEN=… GITCODE_TOKEN=… GITEE_FEED_SIGNING_KEY='{"alg":"ed25519",…}' \
  bash scripts/gitee-sync/sync.sh            # 同步上游最新 release
GITCODE_RELEASE_TAG=v0.2.29 bash scripts/gitee-sync/sync.sh   # 指定 tag
```

## 已知边界

- GitCode **不支持** `releases/latest/download/…` 文件别名（返回 HTML），所有一律用显式 tag 地址。
- `gitee-feed/` 里的 feed 是某次同步时的快照；`strata update` 的序号防降级 guard 意味着
  曾用过更新 feed 的机器不会接受更旧的镜像 feed。
- 上游若更换 feed 签名密钥或 feed 结构，重签机制不受影响（我们只重写 URL 字段）。
- 引擎包体积大（单个 0.5–1.2 GB），首次运行需镜像最新 release 全部资产 + feed 引用的旧 tag 资产，
  总量可达数十 GB；CI 限时 6 小时，超时后重跑即可（脚本幂等，已存在的资产自动跳过）。
