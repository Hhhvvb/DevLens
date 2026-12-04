import re
from dataclasses import dataclass
from urllib.parse import quote, urlsplit
from pathlib import Path
from time import monotonic

from source_archive import MAX_ZIP_BYTES
import httpx

@dataclass(frozen=True)
class GithubRevision:
    repository_id: int
    owner: str
    repo: str
    default_branch: str
    commit_sha: str

def parse_repository_url(url: str) -> tuple[str, str]:
    message = "请输入公开仓库首页地址：https://github.com/owner/repo"

    try:
        parts = urlsplit(url.strip())
    except ValueError:
        raise ValueError(message) from None

    match = re.fullmatch(r"/([A-Za-z0-9-]+)/([A-Za-z0-9_.-]+)/?", parts.path)
    if (
        parts.scheme != "https"
        or parts.netloc.lower() != "github.com"
        or parts.query
        or parts.fragment
        or match is None
        or match.group(2) in {".", ".."}
    ):
        raise ValueError(message)

    return match.group(1), match.group(2)

def _github_json(client: httpx.Client, path: str) -> dict:
    try:
        response = client.get(path)
    except httpx.RequestError as error:
        raise ValueError("暂时无法连接 GitHub，请稍后再试。") from error

    if response.status_code == 404:
        raise ValueError("仓库或默认分支不存在，或仓库不是公开的。")

    if response.status_code == 429 or (
        response.status_code == 403
        and (
            response.headers.get("x-ratelimit-remaining") == "0"
            or "retry-after" in response.headers
        )
    ):
        raise ValueError("GitHub 请求过于频繁，请稍后再试。")

    if response.status_code != 200:
        raise ValueError(f"读取 GitHub 仓库失败（HTTP {response.status_code}）。")

    return response.json()

def resolve_public_repository(url: str) -> GithubRevision:
    owner, repo = parse_repository_url(url)
    path = f"/repos/{owner}/{repo}"

    with httpx.Client(
        base_url="https://api.github.com",
        headers={"Accept": "application/vnd.github+json"},
        timeout=10.0,
        follow_redirects=False,
    ) as client:
        repository = _github_json(client, path)
        if repository.get("visibility" != "public"):
            raise ValueError("目前只支持公开的 GitHub 仓库。")

        branch = repository["default_branch"]
        branch_path = quote(branch, safe="")
        ref = _github_json(client, f"{path}/branches/{branch_path}")
        sha = ref["commit"]["sha"]

    return GithubRevision(
        repository_id=repository["id"],
        owner=owner,
        repo=repo,
        default_branch=branch,
        commit_sha=sha,
    )

def download_repository_zip(revision: GithubRevision, destination: Path) -> None:
    api_url = (
        f"https://api.github.com/repos/{revision.owner}/{revision.repo}"
        f"/zipball/{revision.commit_sha}"
    )
    deadline = monotonic() + 60

    try:
        with httpx.Client(timeout=10.0, follow_redirects=False) as client:
            with client.stream(
                "GET", api_url, headers={"Accept": "application/vnd.github+json"}
            ) as response:
                if response.status_code != 302:
                    raise ValueError(
                        f"GitHub 未返回 ZIP 下载地址（HTTP {response.status_code}）。"
                    )

                download_url = response.headers.get("location", "")

            parts = urlsplit(download_url)
            if parts.scheme != "https" or parts.netloc.lower() != "codeload.github.com":
                raise ValueError("GitHub 返回了无法使用的 ZIP 下载地址。")

            with client.stream("GET", download_url) as response:
                if response.status_code != 200:
                    raise ValueError(
                        f"下载仓库 ZIP 失败（HTTP {response.status_code}）。"
                    )

                downloaded = 0
                with destination.open("wb") as archive:
                    for chunk in response.iter_bytes():
                        if monotonic() > deadline:
                            raise ValueError("下载 GitHub 仓库 ZIP 超时。")

                        downloaded += len(chunk)
                        if downloaded > MAX_ZIP_BYTES:
                            raise ValueError("仓库 ZIP 超过 50 MiB。")

                        archive.write(chunk)
    except httpx.RequestError as error:
        raise ValueError("下载 GitHub 仓库 ZIP 时连接中断。") from error