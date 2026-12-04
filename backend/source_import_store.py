import sqlite3
from contextlib import closing
from pathlib import Path
from datetime import datetime, timezone
from uuid import UUID
from dataclasses import dataclass

from source_import_models import ( SourceImportSnapshot, SourceImportState, )
from conversation_store import ConversationStore

class SourceImportConflictError(Exception):
    pass

@dataclass(frozen=True)
class SourceImportJob:
    snapshot: SourceImportSnapshot
    owner_id: UUID
    file_path: Path | None

class SourceImportStore:
    def __init__(self, database_path: Path):
        self.database_path = database_path

        ConversationStore(database_path)

        with closing(
            sqlite3.connect(self.database_path)
        ) as connection:
            connection.execute(
                """
                CREATE TABLE IF NOT EXISTS source_imports (
                    id TEXT PRIMARY KEY,
                    conversation_id TEXT NOT NULL,
                    owner_id TEXT NOT NULL,
                    file_name TEXT NOT NULL,
                    file_path TEXT NOT NULL,
                    content_sha256 TEXT NOT NULL,
                    state TEXT NOT NULL
                        CHECK (state IN (
                            'queued',
                            'parsing',
                            'indexing',
                            'ready',
                            'failed'
                        )),
                    snapshot_json TEXT NOT NULL,
                    created_at TEXT NOT NULL
                )
                """
            )

            connection.execute(
                """
                CREATE INDEX IF NOT EXISTS
                    source_imports_by_state
                ON source_imports (
                    state,
                    created_at,
                    id
                )
                """
            )

            connection.commit()

    def create(
        self,
        *,
        import_id: UUID,
        conversation_id: UUID,
        owner_id: UUID,
        file_name: str,
        file_path: Path | None = None,
        content_sha256: str = "",
        github_url: str | None = None,
    ) -> SourceImportSnapshot:
        if (file_path is None) == (github_url is None):
            raise ValueError("任务必须指定上传文件或 GitHub 链接其中一种。")

        snapshot = SourceImportSnapshot(
            id=import_id,
            conversation_id=conversation_id,
            file_name=file_name,
            github_url=github_url
        )

        created_at = datetime.now(timezone.utc).isoformat()

        with closing(
            sqlite3.connect(self.database_path)
        ) as connection:
            connection.execute(
                """
                INSERT INTO source_imports (
                    id,
                    conversation_id,
                    owner_id,
                    file_name,
                    file_path,
                    content_sha256,
                    state,
                    snapshot_json,
                    created_at
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    str(snapshot.id),
                    str(snapshot.conversation_id),
                    str(owner_id),
                    snapshot.file_name,
                    str(file_path) if file_path is not None else "",
                    content_sha256,
                    snapshot.state.value,
                    snapshot.model_dump_json(),
                    created_at,
                ),
            )

            connection.commit()

        return snapshot

    def create_or_get(
        self,
        *,
        import_id: UUID,
        conversation_id: UUID,
        owner_id: UUID,
        file_name: str,
        file_path: Path | None = None,
        content_sha256: str = "",
        github_url: str | None = None,
    ) -> tuple[SourceImportSnapshot, bool]:
        try:
            snapshot = self.create(
                import_id=import_id,
                conversation_id=conversation_id,
                owner_id=owner_id,
                file_name=file_name,
                file_path=file_path,
                content_sha256=content_sha256,
                github_url=github_url,
            )

            return snapshot, True

        except sqlite3.IntegrityError as error:
            with closing(
                sqlite3.connect(self.database_path)
            ) as connection:
                connection.row_factory = sqlite3.Row

                row = connection.execute(
                    """
                    SELECT
                        conversation_id,
                        owner_id,
                        file_name,
                        content_sha256,
                        snapshot_json
                    FROM source_imports
                    WHERE id = ?
                    """,
                    (str(import_id),),
                ).fetchone()

            if row is None:
                raise

            snapshot = SourceImportSnapshot.model_validate_json(
                row["snapshot_json"]
            )

            if (
                row["conversation_id"] != str(conversation_id)
                or row["owner_id"] != str(owner_id)
                or row["file_name"] != file_name
                or row["content_sha256"] != content_sha256
                or snapshot.github_url != github_url
            ):
                raise SourceImportConflictError(
                    "同一上传标识已用于其他文件或会话，请重新选择文件。"
                ) from error

            return snapshot, False

    def get_for_owner(
        self,
        import_id: UUID,
        owner_id: UUID,
    ) -> SourceImportSnapshot | None:
        with closing(
            sqlite3.connect(self.database_path)
        ) as connection:
            row = connection.execute(
                """
                SELECT snapshot_json
                FROM source_imports
                WHERE id = ? AND owner_id = ?
                """,
                (str(import_id), str(owner_id)),
            ).fetchone()

        if row is None:
            return None

        return SourceImportSnapshot.model_validate_json(row[0])

    def claim_next(self) -> SourceImportJob | None:
        with closing(
            sqlite3.connect(self.database_path)
        ) as connection:
            connection.row_factory = sqlite3.Row
            connection.execute("BEGIN IMMEDIATE")

            row = connection.execute(
                """
                SELECT snapshot_json, owner_id, file_path
                FROM source_imports
                WHERE state = 'queued'
                ORDER BY created_at ASC, id ASC
                LIMIT 1
                """
            ).fetchone()

            if row is None:
                connection.rollback()
                return None

            snapshot = SourceImportSnapshot.model_validate_json(
                row["snapshot_json"]
            )
            snapshot.state = SourceImportState.parsing

            job = SourceImportJob(
                snapshot=snapshot,
                owner_id=UUID(row["owner_id"]),
                file_path=Path(row["file_path"]) if row["file_path"] else None,
            )

            connection.execute(
                """
                UPDATE source_imports
                SET state = ?, snapshot_json = ?
                WHERE id = ?
                """,
                (
                    snapshot.state.value,
                    snapshot.model_dump_json(),
                    str(snapshot.id),
                ),
            )

            connection.commit()

        return job

    def save_progress(
        self,
        import_id: UUID,
        *,
        state: SourceImportState,
        error_message: str | None = None,
    ) -> SourceImportSnapshot | None:
        if state == SourceImportState.indexing:
            allowed_states = {SourceImportState.parsing}
            error_message = None
        elif state == SourceImportState.failed:
            allowed_states = {
                SourceImportState.parsing,
                SourceImportState.indexing,
            }

            if not error_message or not error_message.strip():
                raise ValueError("导入失败时需要提供错误提示。")

            error_message = error_message.strip()
        else:
            raise ValueError("这里只能保存建索引或失败状态。")

        with closing(
            sqlite3.connect(self.database_path)
        ) as connection:
            connection.execute("BEGIN IMMEDIATE")

            row = connection.execute(
                """
                SELECT snapshot_json
                FROM source_imports
                WHERE id = ?
                """,
                (str(import_id),),
            ).fetchone()

            if row is None:
                connection.rollback()
                return None

            snapshot = SourceImportSnapshot.model_validate_json(row[0])

            if snapshot.state not in allowed_states:
                connection.rollback()
                return None

            snapshot.state = state
            snapshot.error_message = error_message

            connection.execute(
                """
                UPDATE source_imports
                SET state = ?, snapshot_json = ?
                WHERE id = ?
                """,
                (
                    snapshot.state.value,
                    snapshot.model_dump_json(),
                    str(snapshot.id),
                ),
            )

            connection.commit()

        return snapshot

    def finish_ready(
        self,
        import_id: UUID,
        *,
        source_snapshot_id: UUID,
        collection_name: str,
    ) -> SourceImportSnapshot | None:
        if not collection_name.strip():
            raise ValueError("索引集合名称不能为空。")

        now = datetime.now(timezone.utc).isoformat()

        with closing(
            sqlite3.connect(self.database_path)
        ) as connection:
            connection.row_factory = sqlite3.Row
            connection.execute("BEGIN IMMEDIATE")

            row = connection.execute(
                """
                SELECT snapshot_json, owner_id
                FROM source_imports
                WHERE id = ?
                """,
                (str(import_id),),
            ).fetchone()

            if row is None:
                connection.rollback()
                return None

            snapshot = SourceImportSnapshot.model_validate_json(
                row["snapshot_json"]
            )

            if snapshot.state != SourceImportState.indexing:
                connection.rollback()
                return None

            conversation = str(snapshot.conversation_id)
            owner = row["owner_id"]
            source = str(source_snapshot_id)

            membership = connection.execute(
                """
                SELECT 1
                FROM conversation_members AS m
                JOIN conversations AS c
                    ON c.id = m.conversation_id
                WHERE m.conversation_id = ?
                  AND m.user_id = ?
                """,
                (conversation, owner),
            ).fetchone()

            if membership is None:
                raise PermissionError("会话不存在或上传者已无权访问。")

            connection.execute(
                """
                INSERT INTO source_snapshots (
                    id, owner_id, name, collection_name
                )
                VALUES (?, ?, ?, ?)
                """,
                (
                    source,
                    owner,
                    snapshot.file_name,
                    collection_name,
                ),
            )

            connection.execute(
                """
                INSERT INTO conversation_sources (
                    conversation_id,
                    source_snapshot_id,
                    added_by,
                    added_at
                )
                VALUES (?, ?, ?, ?)
                """,
                (
                    conversation,
                    source,
                    owner,
                    now,
                ),
            )

            connection.execute(
                """
                UPDATE conversations
                SET updated_at = ?,
                    turn_revision = turn_revision + 1
                WHERE id = ?
                """,
                (
                    now,
                    conversation,
                ),
            )

            snapshot.state = SourceImportState.ready
            snapshot.source_snapshot_id = source_snapshot_id
            snapshot.error_message = None

            connection.execute(
                """
                UPDATE source_imports
                SET state = ?, snapshot_json = ?
                WHERE id = ?
                """,
                (
                    snapshot.state.value,
                    snapshot.model_dump_json(),
                    str(snapshot.id),
                ),
            )

            connection.commit()

        return snapshot

    def recover_unfinished(self) -> int:
        with closing(
            sqlite3.connect(self.database_path)
        ) as connection:
            connection.execute("BEGIN IMMEDIATE")

            rows = connection.execute(
                """
                SELECT snapshot_json
                FROM source_imports
                WHERE state IN ('parsing', 'indexing')
                """
            ).fetchall()

            for row in rows:
                snapshot = SourceImportSnapshot.model_validate_json(row[0])
                snapshot.state = SourceImportState.failed
                snapshot.error_message = (
                    "导入进程已中断，请重新上传文件。"
                )

                connection.execute(
                    """
                    UPDATE source_imports
                    SET state = ?, snapshot_json = ?
                    WHERE id = ?
                    """,
                    (
                        snapshot.state.value,
                        snapshot.model_dump_json(),
                        str(snapshot.id),
                    ),
                )

            connection.commit()

        return len(rows)
