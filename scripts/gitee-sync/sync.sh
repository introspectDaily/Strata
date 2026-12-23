#!/usr/bin/env bash
# 把上游 Niko1221/Strata 的 release 镜像到 GitCode（introspectDaily/Strata），
# 并维护三个指向 GitCode 的国内下载入口：
#   1. release 目录里的更新 feed：重写并重签后的 strata-feed.json(.sig) 覆盖上传到对应
#      tag 的 release（替换第 1 步镜像过来的上游原版）。feed 里的包地址是相对路径——
#      “和安装包同目录”——只有放在 release 里客户端才能解析下载；
#   2. gitee-feed/：同一份重写 feed 的仓库副本，由 CI 提交到 gitee_sync 分支（存档与
#      复核用；注意 raw.gitcode.com 不提供 .sig 文件，客户端不要直接读这里）；
#   3. install.sh / install.ps1 / make_local_feed.py 里固定的 release 目录地址，
#      每次同步最新 release 时由本脚本自动推进到新版本号。
#
# 由 .github/workflows/gitee-sync.yml 调用，也可本地运行。
# 必需环境变量：
#   GH_TOKEN                 GitHub token（读上游 release）
#   GITCODE_TOKEN            GitCode personal access token（只从 CI Secret 注入，切勿写入仓库）
#   GITEE_FEED_SIGNING_KEY   镜像 feed 签名私钥（完整 key JSON，含 seed，只存 CI Secret）
# 可选：
#   GITCODE_RELEASE_TAG      同步指定 tag（默认上游最新）
#   GITCODE_OWNER / GITCODE_REPO / UPSTREAM_REPO / GITCODE_API_BASE

set -euo pipefail

for v in GH_TOKEN GITCODE_TOKEN GITEE_FEED_SIGNING_KEY; do
  [ -n "${!v:-}" ] || { echo "::error::缺少环境变量 $v" >&2; exit 1; }
done

API="${GITCODE_API_BASE:-https://api.gitcode.com/api/v5}"
GITCODE_OWNER="${GITCODE_OWNER:-introspectDaily}"
GITCODE_REPO="${GITCODE_REPO:-Strata}"
UPSTREAM_REPO="${UPSTREAM_REPO:-Niko1221/Strata}"
GH_FEED_PREFIX="https://github.com/Niko1221/Strata/releases/latest/download/"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
FEED_DIR="$ROOT/gitee-feed"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

urlencode() { jq -nr --arg v "$1" '$v|@uri'; }

# 写一个 curl 配置文件，token 不进命令行参数（进程列表不可见）
curlrc() {
  local f="$WORK/curlrc"
  {
    printf 'url = %s\n' "$(jq -Rr @json <<< "$API$1")"
    printf 'url-query = %s\n' "$(jq -Rr @json <<< "access_token=$GITCODE_TOKEN")"
  } > "$f"
  chmod 600 "$f"
  echo "$f"
}

TAG="${GITCODE_RELEASE_TAG:-$(gh api "repos/$UPSTREAM_REPO/releases/latest" --jq .tag_name)}"
UPSTREAM_LATEST="$(gh api "repos/$UPSTREAM_REPO/releases/latest" --jq .tag_name)"
GITCODE_BASE="https://gitcode.com/$GITCODE_OWNER/$GITCODE_REPO"
etag="$(urlencode "$TAG")"
echo ">> 同步 $UPSTREAM_REPO@$TAG → $GITCODE_OWNER/$GITCODE_REPO"

# 1. 确保 GitCode 上存在对应 release（已存在则复用）
gh api "repos/$UPSTREAM_REPO/releases/tags/$TAG" > "$WORK/gh-full.json"
jq '{tag_name: .tag_name, name: (.name // .tag_name), body: (.body // ""), target_commitish: "main", release_status: (if .prerelease then "pre" else "latest" end)}' \
  "$WORK/gh-full.json" > "$WORK/create.json"
code="$(curl -sS --retry 3 --retry-all-errors --config "$(curlrc "/repos/$GITCODE_OWNER/$GITCODE_REPO/releases")" \
  -o "$WORK/create-resp.json" -w '%{http_code}' -X POST -H 'Content-Type: application/json' --data @"$WORK/create.json")"
if [[ ! "$code" =~ ^2 ]]; then
  grep -q '409\|already exists' "$WORK/create-resp.json" \
    || { echo "::error::创建 GitCode release 失败 (HTTP $code)"; cat "$WORK/create-resp.json"; exit 1; }
  echo ">> GitCode release $TAG 已存在，复用"
fi

# 2. 对比两边资产，列出缺失项
curl -sS --retry 3 -f --config "$(curlrc "/repos/$GITCODE_OWNER/$GITCODE_REPO/releases/tags/$etag")" > "$WORK/gc-release.json"
jq -r '.assets[]?.name' "$WORK/gc-release.json" | sort > "$WORK/have.txt"
jq -r '.assets[].name' "$WORK/gh-full.json" | sort > "$WORK/want.txt"
comm -23 "$WORK/want.txt" "$WORK/have.txt" > "$WORK/missing.txt"
echo ">> 资产：上游 $(wc -l < "$WORK/want.txt") 个，GitCode 已有 $(wc -l < "$WORK/have.txt") 个，缺 $(wc -l < "$WORK/missing.txt") 个"

# 3. 逐个下载并上传缺失资产（上传后删除本地文件，省磁盘；单个 release 可达数 GB）
#    更新 feed 的四个文件不在这里原样镜像：它们由第 5.5 步用重写重签版占位，
#    避免先传一份指向 GitHub 的原版上去。
grep -vxE 'strata-feed(-linux-aarch64)?\.json(\.sig)?' "$WORK/missing.txt" > "$WORK/missing2.txt" || true
mv "$WORK/missing2.txt" "$WORK/missing.txt"
mkdir -p "$WORK/assets"
while IFS= read -r name; do
  [ -n "$name" ] || continue
  echo ">> 上传 $name"
  gh release download "$TAG" --repo "$UPSTREAM_REPO" --pattern "$name" --dir "$WORK/assets" --clobber
  curl -sS --retry 3 -f --config "$(curlrc "/repos/$GITCODE_OWNER/$GITCODE_REPO/releases/$etag/upload_url?file_name=$(urlencode "$name")")" > "$WORK/up.json"
  jq -r '.headers | to_entries[] | "header = \"\(.key): \(.value)\""' "$WORK/up.json" > "$WORK/put.rc"
  code="$(curl -sS --retry 3 --retry-all-errors --config "$WORK/put.rc" \
    -o "$WORK/up-resp" -w '%{http_code}' -X PUT --upload-file "$WORK/assets/$name" "$(jq -r '.url' "$WORK/up.json")")"
  [[ "$code" =~ ^2 ]] || { echo "::error::上传 $name 失败 (HTTP $code)"; cat "$WORK/up-resp"; exit 1; }
  rm -f "$WORK/assets/$name"
done < "$WORK/missing.txt"

# 4. 复核：GitCode 上应一个不缺（更新 feed 的四个文件除外——它们由第 5.5 步用重写版占位，
#    首轮同步时 release 上还没有它们，不算缺）
curl -sS --retry 3 -f --config "$(curlrc "/repos/$GITCODE_OWNER/$GITCODE_REPO/releases/tags/$etag")" > "$WORK/gc-release2.json"
jq -r '.assets[]?.name' "$WORK/gc-release2.json" | sort > "$WORK/have2.txt"
grep -vxE 'strata-feed(-linux-aarch64)?\.json(\.sig)?' "$WORK/want.txt" > "$WORK/want2.txt" || true
if ! comm -23 "$WORK/want2.txt" "$WORK/have2.txt" | grep -q .; then
  echo ">> 资产复核通过"
else
  echo "::error::GitCode 仍缺资产："; comm -23 "$WORK/want2.txt" "$WORK/have2.txt"; exit 1
fi

# 4.5 feed 里还引用着旧 tag 的引擎/模型包（releases/download/<旧tag>/<文件>）。
#     按"被引用"逐个镜像到 GitCode 对应 tag（不整包同步旧 release）。
mirror_referenced() {  # $1 = feed 文件
  local feed="$1" pairs tag file ttag code
  pairs="$(grep -oE 'https://github\.com/Niko1221/Strata/releases/download/[^"]+' "$feed" \
    | sed 's#^https://github\.com/Niko1221/Strata/releases/download/##' | sort -u)"
  [ -n "$pairs" ] || return 0
  # One listing beats one POST+GET per asset: a feed names ~68 files across ~7 tags, and asking about each
  # one separately cost ~136 API calls per run (and a create-release POST that always came back 409).
  # The releases list already carries each release's assets, so read it once and decide locally.
  curl -sS --retry 3 -f --config "$(curlrc "/repos/$GITCODE_OWNER/$GITCODE_REPO/releases?per_page=100")" > "$WORK/all-releases.json"
  jq -r '.[] | .tag_name as $t | (.assets[]? | .name) as $n | "\($t)/\($n)"' "$WORK/all-releases.json" | sort -u > "$WORK/gc-have.txt"
  jq -r '.[].tag_name' "$WORK/all-releases.json" | sort -u > "$WORK/gc-tags.txt"
  echo ">> GitCode 现有 $(wc -l < "$WORK/gc-tags.txt") 个 release / $(wc -l < "$WORK/gc-have.txt") 个资产（一次列表查询）"
  while IFS= read -r pair; do
    [ -n "$pair" ] || continue
    tag="${pair%%/*}"; file="${pair#*/}"
    [ "$tag" = "$TAG" ] && continue
    if grep -Fxq "$tag/$file" "$WORK/gc-have.txt"; then continue; fi
    echo ">> 镜像被引用资产 $tag/$file"
    ttag="$(urlencode "$tag")"
    if ! grep -Fxq "$tag" "$WORK/gc-tags.txt"; then
      code="$(curl -sS --retry 3 --retry-all-errors --config "$(curlrc "/repos/$GITCODE_OWNER/$GITCODE_REPO/releases")" \
        -o "$WORK/old-create-resp.json" -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
        -d "{\"tag_name\":\"$tag\",\"name\":\"$tag\",\"body\":\"mirrored by gitee-sync (referenced assets)\",\"target_commitish\":\"main\",\"release_status\":\"latest\"}")"
      if [[ ! "$code" =~ ^2 ]] && ! grep -q '409\|already exists' "$WORK/old-create-resp.json"; then
        echo "::error::创建 GitCode release $tag 失败 (HTTP $code)"; cat "$WORK/old-create-resp.json"; exit 1
      fi
      echo "$tag" >> "$WORK/gc-tags.txt"
    fi
    gh release download "$tag" --repo "$UPSTREAM_REPO" --pattern "$file" --dir "$WORK/assets" --clobber
    curl -sS --retry 3 -f --config "$(curlrc "/repos/$GITCODE_OWNER/$GITCODE_REPO/releases/$ttag/upload_url?file_name=$(urlencode "$file")")" > "$WORK/up.json"
    jq -r '.headers | to_entries[] | "header = \"\(.key): \(.value)\"" ' "$WORK/up.json" > "$WORK/put.rc"
    code="$(curl -sS --retry 3 --retry-all-errors --config "$WORK/put.rc" \
      -o "$WORK/up-resp" -w '%{http_code}' -X PUT --upload-file "$WORK/assets/$file" "$(jq -r '.url' "$WORK/up.json")")"
    [[ "$code" =~ ^2 ]] || { echo "::error::上传 $tag/$file 失败 (HTTP $code)"; cat "$WORK/up-resp"; exit 1; }
    rm -f "$WORK/assets/$file"
    echo "$tag/$file" >> "$WORK/gc-have.txt"
  done <<< "$pairs"
}

# 5. 重写更新 feed 的下载 URL 并用镜像密钥重签，放进 gitee-feed/
mkdir -p "$FEED_DIR"
for f in strata-feed.json strata-feed-linux-aarch64.json; do
  jq -e --arg n "$f" '[.assets[] | select(.name == $n)] | length > 0' "$WORK/gh-full.json" > /dev/null || continue
  gh release download "$TAG" --repo "$UPSTREAM_REPO" --pattern "$f" --dir "$WORK" --clobber
  mirror_referenced "$WORK/$f"
  jq --arg tagbase "$GITCODE_BASE/releases/download/$TAG/" \
     --arg gcrel "$GITCODE_BASE/releases/" \
     'walk(if type == "string" then
            if startswith("'"$GH_FEED_PREFIX"'") then sub("^'"$GH_FEED_PREFIX"'"; $tagbase)
            elif startswith("https://github.com/Niko1221/Strata/releases/") then sub("^https://github\\.com/Niko1221/Strata/releases/"; $gcrel)
            else . end
          else . end)' \
    "$WORK/$f" > "$FEED_DIR/$f"
  python3 "$HERE/resign.py" "$FEED_DIR/$f"
done

# 5.5 把重写重签后的 feed 送回 GitCode release，覆盖第 1 步镜像过来的上游原版。
#     为什么必须放回 release：feed 里 Control/引擎包的地址是相对路径（“feed 旁边的
#     文件”），客户端按 feed 所在目录解析；而 raw.gitcode.com 只给仓库 gitee-feed/
#     目录供文件，那里没有 tar.gz（404），.sig 也被拒（“暂不支持预览”403）。
#     release 下载通道对任意文件名放行（含 .sig，经一次 302）。
#     按 digest 判断：已是重写版则跳过；不是就先删旧附件再传新的（API 无覆盖语义，
#     附件 id 来自 releases/tags/<tag> 的 assets[].id）。
publish_feed_asset() {  # $1 = gitee-feed/ 下的文件名
  local name="$1" src="$FEED_DIR/$1" ttag have_id have_digest local_digest code
  [ -f "$src" ] || return 0
  ttag="$(urlencode "$TAG")"
  curl -sS --retry 3 -f --config "$(curlrc "/repos/$GITCODE_OWNER/$GITCODE_REPO/releases/tags/$ttag")" > "$WORK/pub-release.json"
  have_id="$(jq -r --arg n "$name" '.assets[]? | select(.name == $n) | .id' "$WORK/pub-release.json")"
  have_digest="$(jq -r --arg n "$name" '.assets[]? | select(.name == $n) | .digest // ""' "$WORK/pub-release.json")"
  local_digest="sha256:$(sha256sum "$src" | cut -d' ' -f1)"
  if [ -n "$have_id" ] && [ "$have_id" != "null" ] && [ "$have_digest" = "$local_digest" ]; then
    echo ">> release 附件 $name 已是重写版，跳过"
    return 0
  fi
  if [ -n "$have_id" ] && [ "$have_id" != "null" ]; then
    echo ">> 替换 release 附件 $name（旧 $have_digest）"
    code="$(curl -sS --retry 3 --retry-all-errors --config "$(curlrc "/repos/$GITCODE_OWNER/$GITCODE_REPO/releases/$ttag/attach_files/$have_id")" \
      -o "$WORK/pub-del-resp" -w '%{http_code}' -X DELETE)"
    [[ "$code" =~ ^2 ]] || { echo "::error::删除旧附件 $name 失败 (HTTP $code)"; cat "$WORK/pub-del-resp"; exit 1; }
  fi
  echo ">> 上传重写版 $name 到 release $TAG"
  curl -sS --retry 3 -f --config "$(curlrc "/repos/$GITCODE_OWNER/$GITCODE_REPO/releases/$ttag/upload_url?file_name=$(urlencode "$name")")" > "$WORK/up.json"
  jq -r '.headers | to_entries[] | "header = \"\(.key): \(.value)\""' "$WORK/up.json" > "$WORK/put.rc"
  code="$(curl -sS --retry 3 --retry-all-errors --config "$WORK/put.rc" \
    -o "$WORK/up-resp" -w '%{http_code}' -X PUT --upload-file "$src" "$(jq -r '.url' "$WORK/up.json")")"
  [[ "$code" =~ ^2 ]] || { echo "::error::上传 $name 失败 (HTTP $code)"; cat "$WORK/up-resp"; exit 1; }
}
for feed_name in strata-feed.json strata-feed.json.sig strata-feed-linux-aarch64.json strata-feed-linux-aarch64.json.sig; do
  publish_feed_asset "$feed_name"
done

# 6. 把 install.sh / install.ps1 / make_local_feed.py 里固定的 release 目录推进到本 tag
#    （仅当本 tag 就是上游最新时推进，避免同步旧版本时把地址往回改）
if [ "$TAG" = "$UPSTREAM_LATEST" ]; then
  new="$GITCODE_BASE/releases/download/$TAG"
  old="$(sed -n 's#.*STRATA_FEED:-\(https://[^}]*\).*#\1#p' "$ROOT/tools/packaging/install.sh" | head -1)"
  if [ -n "$old" ] && [ "$old" != "$new" ]; then
    for file in tools/packaging/install.sh tools/packaging/install.ps1 tools/packaging/make_local_feed.py; do
      sed -i "s|$old|$new|g" "$ROOT/$file"
    done
    echo ">> 固定 release 地址：$old → $new"
  fi
fi

# 7. 记录状态（仅 tag 变化时改写，避免 CI 每次空提交形成循环）
state="$HERE/state.json"
last="$(jq -r '.last_tag // ""' "$state" 2>/dev/null || true)"
if [ "$last" != "$TAG" ]; then
  jq -n --arg tag "$TAG" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{last_tag: $tag, synced_at: $at}' > "$state"
  echo ">> state.json：$last → $TAG"
fi

echo ">> 完成：$TAG"
