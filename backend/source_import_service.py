import traceback
from uuid import uuid4

import chromadb
from sentence_transformers import SentenceTransformer
from pathlib import Path
from tempfile import TemporaryDirectory

from github_source import download_repository_zip, resolve_public_repository
from build_index import build_index
from source_import_models import SourceImportSnapshot, SourceImportState
from source_import_parser import SourceImportParser
from source_import_store import SourceImportJob, SourceImportStore

class SourceImportService:
    def __init__(self, model: SentenceTransformer):
        self.model = model
        self.parser = SourceImportParser()

    def execute(
        self,
        store: SourceImportStore,
        job: SourceImportJob,
    ) -> SourceImportSnapshot | None:
        source_snapshot_id = uuid4()
        collection_name = f"upload-{uuid4().hex}"
        index_built = False

        try:
            if job.snapshot.github_url is not None:
                revision = resolve_public_repository(job.snapshot.github_url)
                with TemporaryDirectory() as folder:
                    archive_path = Path(folder) / "repository.zip"
                    download_repository_zip(revision, archive_path)
                    chunks = self.parser.parse_chunks(archive_path)
            else:
                if job.file_path is None:
                    raise ValueError("导入任务缺少上传文件。")
                chunks = self.parser.parse_chunks(job.file_path)

            saved = store.save_progress(
                job.snapshot.id,
                state=SourceImportState.indexing,
            )

            if saved is None:
                return None

            count = build_index(
                chunks,
                collection_name,
                model=self.model,
            )
            index_built = True

            if count <= 0:
                raise RuntimeError("索引中没有可用片段。")

            saved = store.finish_ready(
                job.snapshot.id,
                source_snapshot_id=source_snapshot_id,
                collection_name=collection_name,
            )

            if saved is None:
                raise RuntimeError("任务状态已变化，无法完成导入。")

            return saved

        except Exception as error:
            if index_built:
                current = store.get_for_owner(
                    job.snapshot.id,
                    job.owner_id,
                )

                if (
                    current is not None
                    and current.state == SourceImportState.ready
                    and current.source_snapshot_id == source_snapshot_id
                ):
                    traceback.print_exception(error)
                    return current

                try:
                    client = chromadb.HttpClient(
                        host="127.0.0.1",
                        port=8001,
                    )
                    client.delete_collection(name=collection_name)
                except Exception as cleanup_error:
                    error.add_note(
                        f"清理未关联的索引失败：{cleanup_error}"
                    )

            traceback.print_exception(error)

            message = "文件导入失败，请稍后重试。"

            if isinstance(error, (ValueError, PermissionError)):
                message = str(error)

            return store.save_progress(
                job.snapshot.id,
                state=SourceImportState.failed,
                error_message=message,
            )
