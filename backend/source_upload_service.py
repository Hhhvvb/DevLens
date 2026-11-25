import hashlib
from collections.abc import AsyncIterator
from pathlib import Path

import anyio
from starlette.concurrency import run_in_threadpool

MAX_SOURCE_UPLOAD_BYTES = 50 * 1024 * 1024

class SourceUploadTooLargeError(ValueError):
    pass

async def remove_source_upload(file_path: Path) -> None:
    with anyio.CancelScope(shield=True):
        await run_in_threadpool(file_path.unlink, missing_ok=True)
        await run_in_threadpool(file_path.parent.rmdir)

async def save_source_upload(
    chunks: AsyncIterator[bytes],
    file_path: Path,
) -> str:
    await run_in_threadpool(
        file_path.parent.mkdir,
        parents=True,
        exist_ok=False,
    )

    size = 0
    digest = hashlib.sha256()
    completed = False

    try:
        async with await anyio.open_file(file_path, "xb") as output:
            async for chunk in chunks:
                size += len(chunk)

                if size > MAX_SOURCE_UPLOAD_BYTES:
                    raise SourceUploadTooLargeError(
                        "单个文件不能超过 50 MiB。"
                    )

                await output.write(chunk)
                digest.update(chunk)

            if size == 0:
                raise ValueError("上传的文件不能为空。")

        completed = True
        return digest.hexdigest()
    finally:
        if not completed:
            await remove_source_upload(file_path)
