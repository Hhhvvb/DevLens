import fcntl
import sqlite3
import time
from pathlib import Path

from dotenv import load_dotenv
from sentence_transformers import SentenceTransformer

from source_import_service import SourceImportService
from source_import_store import SourceImportStore

def main() -> None:
    backend_path = Path(__file__).resolve().parent
    load_dotenv(backend_path / ".env")

    store = SourceImportStore(
        backend_path / ".data" / "generations.sqlite3"
    )

    recovered_count = store.recover_unfinished()
    print("已处理遗留导入任务：", recovered_count, flush=True)

    print("正在加载导入用 embedding 模型...", flush=True)
    model = SentenceTransformer(
        "intfloat/multilingual-e5-small",
        device="cpu",
    )

    service = SourceImportService(model)
    print("文件导入执行器已就绪。", flush=True)

    while True:
        try:
            job = store.claim_next()
        except sqlite3.OperationalError as error:
            if error.sqlite_errorcode != sqlite3.SQLITE_BUSY:
                raise

            print("任务数据库正忙，稍后重试。", flush=True)
            time.sleep(1)
            continue

        if job is None:
            time.sleep(0.5)
            continue

        print("开始导入：", job.snapshot.id, flush=True)

        result = service.execute(store, job)

        if result is not None:
            print(
                "导入状态：",
                result.id,
                result.state.value,
                flush=True,
            )

if __name__ == "__main__":
    lock_path = (
        Path(__file__).resolve().parent
        / ".data"
        / "source_import_worker.lock"
    )
    lock_path.parent.mkdir(parents=True, exist_ok=True)

    with lock_path.open("a") as lock_file:
        try:
            fcntl.flock(
                lock_file.fileno(),
                fcntl.LOCK_EX | fcntl.LOCK_NB,
            )
        except BlockingIOError:
            raise SystemExit(
                "已有文件导入执行器正在运行，请先关闭它。"
            )

        try:
            main()
        except KeyboardInterrupt:
            print("文件导入执行器已退出。", flush=True)
