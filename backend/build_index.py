from pathlib import Path

import chromadb
from sentence_transformers import SentenceTransformer
from argparse import ArgumentParser
from uuid import uuid4
from collections import deque
from dataclasses import replace
from tempfile import TemporaryDirectory
from zipfile import BadZipFile

from github_source import download_repository_zip, resolve_public_repository
from repo_context import CodeChunk, load_code_chunks
from source_archive import load_zip_code_chunks
from source_snapshot_store import SourceSnapshot, SourceSnapshotStore
from user_store import UserStore

INDEX_PATH = Path(__file__).resolve().parent / ".chroma"
COLLECTION_NAME = "devlens-code-e5-small-v1"

def split_for_embedding(
    chunks: list[CodeChunk],
    tokenizer,
    max_tokens: int,
) -> list[CodeChunk]:
    if max_tokens <= 0:
        raise ValueError("max_tokens 必须大于 0")

    pending = deque(chunks)
    result: list[CodeChunk] = []

    while pending:
        chunk = pending.popleft()

        text = f"passage: {chunk.path}\n{chunk.content}"
        token_ids = tokenizer.encode(
            text,
            truncation=False,
        )

        if len(token_ids) <= max_tokens:
            result.append(chunk)
            continue

        lines = chunk.content.split("\n")

        if len(lines) > 1:
            middle = len(lines) // 2

            left = replace(
                chunk,
                end_line=chunk.start_line + middle - 1,
                content="\n".join(lines[:middle]),
            )
            right = replace(
                chunk,
                start_line=chunk.start_line + middle,
                content="\n".join(lines[middle:]),
            )
        else:
            if chunk.source_kind != "document":
                raise ValueError(
                    f"单行源码过长：{chunk.path}:{chunk.start_line}"
                )

            if len(chunk.content) <= 1:
                raise ValueError(
                    f"文件名或片段无法满足模型长度限制：{chunk.path}"
                )

            middle = len(chunk.content) // 2

            left = replace(
                chunk,
                content=chunk.content[:middle],
            )
            right = replace(
                chunk,
                content=chunk.content[middle:],
            )

        pending.appendleft(right)
        pending.appendleft(left)

    return result

def build_index(
    chunks: list[CodeChunk],
    collection_name: str,
    *,
    refresh_existing: bool = False,
    model: SentenceTransformer | None = None,
) -> int:
    if not chunks:
        raise ValueError("没有源码片段，停止建立索引。")

    if model is None:
        print("正在加载 embedding 模型...")

        model = SentenceTransformer(
            "intfloat/multilingual-e5-small",
            device="cpu",
        )

    chunks = split_for_embedding(
        chunks,
        model.tokenizer,
        model.max_seq_length,
    )

    ids = []
    texts = []
    documents = []
    metadatas = []

    for index, chunk in enumerate(chunks):
        if chunk.source_kind == "document":
            page = (
                chunk.page_number
                if chunk.page_number is not None
                else "none"
            )

            chunk_id = (
                f"document:{chunk.path}:P{page}:"
                f"{chunk.start_line}-{chunk.end_line}:{index}"
            )
        else:
            chunk_id = f"{chunk.path}:{chunk.start_line}-{chunk.end_line}"

        text = f"passage: {chunk.path}\n{chunk.content}"

        token_ids = model.tokenizer.encode(
            text,
            truncation=False,
        )

        if len(token_ids) > model.max_seq_length:
            raise ValueError(
                f"片段过长，需要重新切分：{chunk_id}"
            )

        metadata = {
            "path": chunk.path,
            "start_line": chunk.start_line,
            "end_line": chunk.end_line,
            "source_kind": chunk.source_kind,
        }

        if chunk.page_number is not None:
            metadata["page_number"] = chunk.page_number

        ids.append(chunk_id)
        texts.append(text)
        documents.append(chunk.content)
        metadatas.append(metadata)


    vectors = model.encode(
        texts,
        normalize_embeddings=True,
    )

    client = chromadb.HttpClient(
        host="127.0.0.1",
        port=8001,
    )

    batch_size = min(128, client.get_max_batch_size())
    collection = client.create_collection(
        name=collection_name,
        embedding_function=None,
        configuration={"hnsw": {"space": "cosine"}},
        get_or_create=refresh_existing,
    )

    try:
        for start in range(0, len(ids), batch_size):
            end = start + batch_size
            collection.upsert(
                ids=ids[start:end],
                embeddings=vectors[start:end].tolist(),
                documents=documents[start:end],
                metadatas=metadatas[start:end],
            )

        if refresh_existing:
            current_ids = set(ids)
            stored_ids = collection.get(include=[])["ids"]
            stale_ids = [
                stored_id for stored_id in stored_ids
                if stored_id not in current_ids
            ]

            for start in range(0, len(stale_ids), batch_size):
                collection.delete(ids=stale_ids[start:start + batch_size])

        return collection.count()
    except Exception as error:
        if not refresh_existing:
            try:
                client.delete_collection(name=collection_name)
            except Exception as cleanup_error:
                error.add_note(f"清理失败的索引 {collection_name}：{cleanup_error}")
        raise

def main() -> None:
    parser = ArgumentParser(description="为 DevLens 源码建立索引")
    inputs = parser.add_mutually_exclusive_group()
    inputs.add_argument("--zip", type=Path, help="要索引的本地 ZIP 文件")
    inputs.add_argument("--github", help="公开 GitHub 仓库的首页地址")
    parser.add_argument("--owner-email", help="登记源码版本的 DevLens 账号邮箱")
    args = parser.parse_args()

    database_path = (Path(__file__).resolve().parent / ".data" / "generations.sqlite3")
    owner = None

    if args.owner_email is not None:
        if args.zip is None and args.github is None:
            parser.error("--owner-email 需要和 --zip 或 --github。")

        owner = UserStore(database_path).get_by_email(args.owner_email)
        if owner is None:
            parser.error("找不到该邮箱对应的 DevLens 账号。")

    if args.zip is None and args.github is None:
        collection_name = COLLECTION_NAME
        count = build_index(
            load_code_chunks(),
            collection_name,
            refresh_existing=True,
        )
    else:
        try:
            if args.github is not None:
                revision = resolve_public_repository(args.github)
                print(
                    f"仓库：{revision.owner}/{revision.repo}，"
                    f"分支：{revision.default_branch}，提交：{revision.commit_sha}",
                    flush=True,
                )
                with TemporaryDirectory() as folder:
                    archive_path = Path(folder) / "repository.zip"
                    download_repository_zip(revision, archive_path)
                    chunks = load_zip_code_chunks(archive_path)

                source_name = (
                    f"{revision.owner}/{revision.repo}@{revision.commit_sha[:12]}"
                )
                collection_name = f"github-{uuid4().hex}"
            else:
                chunks = load_zip_code_chunks(args.zip)
                source_name = args.zip.stem
                collection_name = f"zip-{uuid4().hex}"
        except (ValueError, OSError, BadZipFile) as error:
            parser.error(str(error))

        count = build_index(chunks, collection_name)

        if owner is not None:
            snapshot_id = uuid4()
            SourceSnapshotStore(database_path).register_ready(
                SourceSnapshot(
                    id=snapshot_id,
                    owner_id=owner.id,
                    name=source_name,
                    collection_name=collection_name,
                )
            )
            print(f"源码版本 ID：{snapshot_id}")

    print(f"索引集合：{collection_name}")
    print(f"索引中的片段数量：{count}")

if __name__ == "__main__":
    main()
