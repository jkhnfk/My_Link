#!/usr/bin/env python3
"""把本地发布包上传为 GitHub Release（幂等：已存在则更新说明并覆盖同名资产）。

用法:
    python3 Scripts/publish_release.py            # 版本号取自 Packaging/Info.plist
    python3 Scripts/publish_release.py --dry-run  # 只打印将要执行的动作
    python3 Scripts/publish_release.py --tag v1.0.2

约定:
    - 发布说明: Docs/release-notes/<tag>.md
    - 发布资产: dist/MyLink-<version>-universal.zip 与同名 .sha256
    - 凭据:     git credential-osxkeychain (host=github.com)
    - 仓库:     git remote get-url origin 解析出的 <owner>/<repo>
"""
from __future__ import annotations

import argparse
import hashlib
import json
import plistlib
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parent.parent
API_ROOT = "https://api.github.com"


def run(cmd: list[str], input_text: str | None = None) -> str:
    proc = subprocess.run(cmd, input=input_text, text=True, capture_output=True, cwd=ROOT_DIR)
    if proc.returncode != 0:
        sys.exit(f"命令失败: {' '.join(cmd)}\n{proc.stderr.strip()}")
    return proc.stdout


def resolve_repo() -> str:
    url = run(["git", "remote", "get-url", "origin"]).strip()
    match = re.search(r"github\.com[:/](?P<repo>[^/]+/[^/]+?)(?:\.git)?$", url)
    if not match:
        sys.exit(f"无法从 origin 解析 GitHub 仓库: {url}")
    return match.group("repo")


def resolve_token() -> str:
    output = run(
        ["git", "credential-osxkeychain", "get"],
        input_text="protocol=https\nhost=github.com\n\n",
    )
    for line in output.splitlines():
        if line.startswith("password="):
            return line[len("password="):].strip()
    sys.exit("未能从 git credential-osxkeychain 获取 github.com 令牌")


def api(method: str, path: str, token: str, payload: dict | None = None) -> tuple[int, dict | list]:
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    request = urllib.request.Request(
        f"{API_ROOT}{path}",
        data=data,
        method=method,
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "Content-Type": "application/json",
            "User-Agent": "MyLink-publish-release",
        },
    )
    try:
        with urllib.request.urlopen(request) as response:
            body = response.read().decode("utf-8")
            return response.status, (json.loads(body) if body else {})
    except urllib.error.HTTPError as error:
        body = error.read().decode("utf-8")
        try:
            parsed = json.loads(body) if body else {}
        except json.JSONDecodeError:
            parsed = {"message": body}
        return error.code, parsed


def upload_asset(upload_url: str, token: str, file_path: Path, name: str, content_type: str) -> dict:
    url = f"{upload_url.split('{')[0]}?{urllib.parse.urlencode({'name': name})}"
    request = urllib.request.Request(
        url,
        data=file_path.read_bytes(),
        method="POST",
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
            "Content-Type": content_type,
            "Content-Length": str(file_path.stat().st_size),
            "User-Agent": "MyLink-publish-release",
        },
    )
    try:
        with urllib.request.urlopen(request) as response:
            return json.loads(response.read().decode("utf-8"))
    except urllib.error.HTTPError as error:
        sys.exit(f"上传 {name} 失败: HTTP {error.code} {error.read().decode('utf-8', 'replace')}")


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def main() -> None:
    info_plist = ROOT_DIR / "Packaging" / "Info.plist"
    with info_plist.open("rb") as handle:
        version = plistlib.load(handle)["CFBundleShortVersionString"]

    parser = argparse.ArgumentParser(description="发布 MyLink GitHub Release")
    parser.add_argument("--tag", default=f"v{version}", help="Git tag（默认 v<Info.plist 版本号>）")
    parser.add_argument("--notes", default=None, help="发布说明 Markdown（默认 Docs/release-notes/<tag>.md）")
    parser.add_argument("--zip", default=str(ROOT_DIR / "dist" / f"MyLink-{version}-universal.zip"), help="发布压缩包路径")
    parser.add_argument("--dry-run", action="store_true", help="只打印动作，不真正调用 API")
    args = parser.parse_args()

    tag: str = args.tag
    notes_path = Path(args.notes) if args.notes else ROOT_DIR / "Docs" / "release-notes" / f"{tag}.md"
    zip_path = Path(args.zip)
    checksum_path = zip_path.with_name(zip_path.name + ".sha256")

    for required in (notes_path, zip_path, checksum_path):
        if not required.is_file():
            sys.exit(f"缺少文件: {required}")
    body = notes_path.read_text(encoding="utf-8").strip()
    if not body:
        sys.exit(f"发布说明为空: {notes_path}")

    local_digest = sha256_of(zip_path)
    recorded = checksum_path.read_text(encoding="utf-8").split()[0]
    if recorded != local_digest:
        sys.exit(f"校验和不匹配: {checksum_path} 记录 {recorded}，实际 {local_digest}")

    repo = resolve_repo()
    print(f"仓库: {repo}")
    print(f"标签: {tag}   说明: {notes_path.relative_to(ROOT_DIR)} ({len(body)} 字符)")
    print(f"资产: {zip_path.name} ({zip_path.stat().st_size} 字节, sha256={local_digest})")

    if args.dry_run:
        print("（dry-run）未调用 GitHub API。")
        return

    token = resolve_token()
    release_fields = {"name": f"MyLink {tag}", "body": body, "draft": False, "prerelease": False, "make_latest": "true"}

    status, existing = api("GET", f"/repos/{repo}/releases/tags/{tag}", token)
    if status == 200:
        print(f"Release 已存在 (id={existing['id']})，更新标题与说明...")
        status, release = api("PATCH", f"/repos/{repo}/releases/{existing['id']}", token, release_fields)
    else:
        print("创建新 Release...")
        status, release = api(
            "POST",
            f"/repos/{repo}/releases",
            token,
            {"tag_name": tag, "target_commitish": run(["git", "rev-parse", "HEAD"]).strip(), **release_fields},
        )
    if status // 100 != 2:
        sys.exit(f"写入 Release 失败: HTTP {status} {release}")

    release_id = release["id"]
    upload_url = release["upload_url"]
    for path, content_type in ((zip_path, "application/zip"), (checksum_path, "text/plain")):
        _, current = api("GET", f"/repos/{repo}/releases/{release_id}/assets", token)
        for asset in current if isinstance(current, list) else []:
            if asset["name"] == path.name:
                print(f"删除同名旧资产: {path.name}")
                api("DELETE", f"/repos/{repo}/releases/assets/{asset['id']}", token)
        print(f"上传: {path.name}")
        asset = upload_asset(upload_url, token, path, path.name, content_type)
        digest = (asset.get("digest") or "").removeprefix("sha256:")
        if digest and path == zip_path and digest != local_digest:
            sys.exit(f"上传后摘要不一致: 远端 {digest} 本地 {local_digest}")
        print(f"   ✔ {asset['name']} ({asset.get('size')} 字节)")

    _, final = api("GET", f"/repos/{repo}/releases/tags/{tag}", token)
    print("")
    print("✅ GitHub Release 发布完成")
    print(f"   • 页面: {final['html_url']}")
    print(f"   • 说明: {len(final.get('body') or '')} 字符 · draft={final['draft']} · prerelease={final['prerelease']}")
    for asset in final.get("assets", []):
        print(f"   • 资产: {asset['name']} ({asset['size']} 字节, {asset.get('digest')})")


if __name__ == "__main__":
    main()
