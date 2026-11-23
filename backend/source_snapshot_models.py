from uuid import UUID

from pydantic import BaseModel

class SourceSnapshotSummary(BaseModel):
    id: UUID
    name: str