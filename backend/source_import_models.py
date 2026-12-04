from enum import Enum
from uuid import UUID

from pydantic import BaseModel, Field

class SourceImportState(str, Enum):
    queued = "queued"
    parsing = "parsing"
    indexing = "indexing"
    ready = "ready"
    failed = "failed"

class SourceImportSnapshot(BaseModel):
    id: UUID
    conversation_id: UUID
    file_name: str = Field(min_length=1, max_length=255)
    state: SourceImportState = SourceImportState.queued
    source_snapshot_id: UUID | None = None
    error_message: str | None = None
    github_url: str | None = None
