import sqlite3

from contextlib import closing
from datetime import datetime, timezone, timedelta
from pathlib import Path
from uuid import UUID, uuid4

from source_snapshot_store import ( SourceSnapshot, SourceSnapshotStore )
from conversation_models import ( ConversationMemberSummary, ConversationListItem, IncomingConversationInvitation, ConversationMessage, ConversationSummary, CreateConversationRequest )

class ConversationStore:
    def __init__(self, database_path: Path):
        self.database_path = database_path

        self.database_path.parent.mkdir(
            parents=True,
            exist_ok=True,
        )

        SourceSnapshotStore(database_path)

        with closing(
            sqlite3.connect(self.database_path)
        ) as connection:
            connection.execute("BEGIN IMMEDIATE")

            connection.execute(
                """
                CREATE TABLE IF NOT EXISTS conversations (
                    id TEXT PRIMARY KEY,
                    title TEXT NOT NULL,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL,
                    turn_revision INTEGER NOT NULL DEFAULT 0,
                    source_snapshot_id TEXT
                )
                """
            )

            columns = connection.execute(
                "PRAGMA table_info(conversations)"
            ).fetchall()

            if not any(column[1] == "turn_revision" for column in columns):
                connection.execute(
                    """
                    ALTER TABLE conversations
                    ADD COLUMN turn_revision INTEGER NOT NULL DEFAULT 0
                    """
                )

            if not any(column[1] == "source_snapshot_id" for column in columns):
                connection.execute(
                    "ALTER TABLE conversations ADD COLUMN source_snapshot_id TEXT"
                )

            connection.execute(
                """
                CREATE TABLE IF NOT EXISTS conversation_messages (
                    id TEXT PRIMARY KEY,
                    conversation_id TEXT NOT NULL,
                    sequence INTEGER NOT NULL CHECK(sequence >= 1),
                    message_json TEXT NOT NULL,
                    UNIQUE(conversation_id, sequence)
                )
                """
            )

            connection.execute(
                """
                CREATE TABLE IF NOT EXISTS conversation_sources (
                    conversation_id TEXT NOT NULL,
                    source_snapshot_id TEXT NOT NULL,
                    added_by TEXT NOT NULL,
                    added_at TEXT NOT NULL,
                    PRIMARY KEY (
                        conversation_id,
                        source_snapshot_id
                    )
                )
                """
            )

            connection.execute(
                """
                CREATE TABLE IF NOT EXISTS conversation_members (
                    conversation_id TEXT NOT NULL,
                    user_id TEXT NOT NULL,
                    role TEXT NOT NULL
                        CHECK (role IN ('owner', 'admin', 'member')),
                    joined_at TEXT NOT NULL,
                    last_read_sequence INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (conversation_id, user_id)
                )
                """
            )

            member_columns = connection.execute(
                "PRAGMA table_info(conversation_members)"
            ).fetchall()

            if not any(column[1] == "last_read_sequence" for column in member_columns):
                connection.execute(
                    """
                    ALTER TABLE conversation_members
                    ADD COLUMN last_read_sequence INTEGER NOT NULL DEFAULT 0
                    """
                )

                connection.execute(
                    """
                    UPDATE conversation_members AS member
                    SET last_read_sequence = (
                        SELECT COALESCE(MAX(message.sequence), 0)
                        FROM conversation_messages AS message
                        WHERE message.conversation_id = member.conversation_id
                    )
                    """
                )

            connection.execute(
                """
                CREATE INDEX IF NOT EXISTS
                    conversation_members_by_user
                ON conversation_members (user_id)
                """
            )

            connection.execute(
                """
                CREATE UNIQUE INDEX IF NOT EXISTS
                    one_owner_per_conversation
                ON conversation_members (conversation_id)
                WHERE role = 'owner'
                """
            )

            connection.execute(
                """
                CREATE TABLE IF NOT EXISTS conversation_invitations (
                    id TEXT PRIMARY KEY,
                    conversation_id TEXT NOT NULL,
                    inviter_id TEXT NOT NULL,
                    recipient_id TEXT NOT NULL,
                    status TEXT NOT NULL DEFAULT 'pending'
                        CHECK (status IN (
                            'pending', 'accepted', 'declined',
                            'revoked', 'expired'
                        )),
                    created_at TEXT NOT NULL,
                    expires_at TEXT NOT NULL,
                    responded_at TEXT,
                    CHECK (inviter_id <> recipient_id)
                )
                """
            )

            connection.execute(
                """
                CREATE UNIQUE INDEX IF NOT EXISTS
                    one_pending_invitation_per_recipient
                ON conversation_invitations (
                    conversation_id,
                    recipient_id
                )
                WHERE status = 'pending'
                """
            )

            connection.execute(
                """
                INSERT INTO conversation_sources (
                    conversation_id,
                    source_snapshot_id,
                    added_by,
                    added_at
                )
                SELECT
                    c.id,
                    c.source_snapshot_id,
                    m.user_id,
                    c.created_at
                FROM conversations AS c
                JOIN conversation_members AS m
                    ON m.conversation_id = c.id
                    AND m.role = 'owner'
                JOIN source_snapshots AS s
                    ON s.id = c.source_snapshot_id
                    AND s.owner_id = m.user_id
                WHERE c.source_snapshot_id IS NOT NULL
                ON CONFLICT(
                    conversation_id,
                    source_snapshot_id
                ) DO NOTHING
                """
            )

            connection.commit()

    def create_or_get(
        self,
        request: CreateConversationRequest,
        user_id: UUID,
    ) -> ConversationSummary:
        title = request.title.strip()

        source_snapshot_id = (
            str(request.source_snapshot_id)
            if request.source_snapshot_id is not None
            else None
        )

        if not title:
            raise ValueError("会话标题不能只包含空白字符。")

        now = datetime.now(timezone.utc).isoformat()

        with closing(
            sqlite3.connect(self.database_path)
        ) as connection:
            connection.row_factory = sqlite3.Row
            connection.execute("BEGIN IMMEDIATE")

            row = connection.execute(
                """
                SELECT
                    c.id,
                    c.title,
                    c.created_at,
                    c.updated_at,
                    c.source_snapshot_id,
                    (
                        SELECT COUNT(*)
                        FROM conversation_members AS member
                        WHERE member.conversation_id = c.id
                    ) AS member_count
                FROM conversations AS c
                WHERE c.id = ?
                """,
                (str(request.id),),
            ).fetchone()

            if row is not None:
                membership = connection.execute(
                    """
                    SELECT role
                    FROM conversation_members
                    WHERE conversation_id = ?
                      AND user_id = ?
                    """,
                    (str(request.id), str(user_id)),
                ).fetchone()

                if membership is None:
                    raise PermissionError("会话不存在或无权访问。")

                if row["source_snapshot_id"] != source_snapshot_id:
                    raise ValueError("会话已绑定其他源码版本。")

                return ConversationSummary.model_validate(dict(row))

            if source_snapshot_id is not None:
                snapshot = connection.execute(
                    """
                    SELECT 1
                    FROM source_snapshots
                    WHERE id = ? AND owner_id = ?
                    """,
                    (source_snapshot_id, str(user_id)),
                ).fetchone()

                if snapshot is None:
                    raise PermissionError("源码版本不存在或无权使用。")

            connection.execute(
                """
                INSERT INTO conversations (
                    id,
                    title,
                    created_at,
                    updated_at,
                    source_snapshot_id
                )
                VALUES (?, ?, ?, ?, ?)
                """,
                (
                    str(request.id),
                    title,
                    now,
                    now,
                    source_snapshot_id,
                )
            )

            connection.execute(
                """
                INSERT INTO conversation_members (
                    conversation_id,
                    user_id,
                    role,
                    joined_at
                )
                VALUES (?, ?, 'owner', ?)
                """,
                (
                    str(request.id),
                    str(user_id),
                    now,
                ),
            )

            if source_snapshot_id is not None:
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
                        str(request.id),
                        source_snapshot_id,
                        str(user_id),
                        now,
                    ),
                )

            result = ConversationSummary(
                id=request.id,
                title=title,
                created_at=now,
                updated_at=now,
                member_count=1,
                source_snapshot_id=request.source_snapshot_id,
            )

            connection.commit()

            return result

    def add_source(
        self,
        conversation_id: UUID,
        source_snapshot_id: UUID,
        user_id: UUID,
    ) -> None:
        conversation = str(conversation_id)
        snapshot = str(source_snapshot_id)
        user = str(user_id)
        now = datetime.now(timezone.utc).isoformat()

        with closing(
            sqlite3.connect(self.database_path)
        ) as connection:
            connection.execute("BEGIN IMMEDIATE")

            membership = connection.execute(
                """
                SELECT 1
                FROM conversation_members
                WHERE conversation_id = ?
                  AND user_id = ?
                """,
                (conversation, user),
            ).fetchone()

            if membership is None:
                raise PermissionError("会话不存在或无权访问。")

            source = connection.execute(
                """
                SELECT 1
                FROM source_snapshots
                WHERE id = ?
                  AND owner_id = ?
                """,
                (snapshot, user),
            ).fetchone()

            if source is None:
                raise PermissionError("源码版本不存在或无权使用。")

            cursor = connection.execute(
                """
                INSERT INTO conversation_sources (
                    conversation_id,
                    source_snapshot_id,
                    added_by,
                    added_at
                )
                VALUES (?, ?, ?, ?)
                ON CONFLICT(
                    conversation_id,
                    source_snapshot_id
                ) DO NOTHING
                """,
                (
                    conversation,
                    snapshot,
                    user,
                    now,
                ),
            )

            if cursor.rowcount > 0:
                connection.execute(
                    """
                    UPDATE conversations
                    SET updated_at = ?,
                        turn_revision = turn_revision + 1
                    WHERE id = ?
                    """,
                    (now, conversation),
                )

            connection.commit()

    def list_sources(
        self,
        conversation_id: UUID,
        user_id: UUID,
    ) -> list[SourceSnapshot]:
        with closing(
            sqlite3.connect(self.database_path)
        ) as connection:
            connection.row_factory = sqlite3.Row

            membership = connection.execute(
                """
                SELECT 1
                FROM conversation_members
                WHERE conversation_id = ?
                  AND user_id = ?
                """,
                (str(conversation_id), str(user_id)),
            ).fetchone()

            if membership is None:
                raise PermissionError("会话不存在或无权访问。")

            rows = connection.execute(
                """
                SELECT
                    s.id,
                    s.owner_id,
                    s.name,
                    s.collection_name
                FROM conversation_sources AS link
                JOIN source_snapshots AS s
                    ON s.id = link.source_snapshot_id
                WHERE link.conversation_id = ?
                ORDER BY link.added_at ASC, s.id ASC
                """,
                (str(conversation_id),),
            ).fetchall()

        return [
            SourceSnapshot(
                id=UUID(row["id"]),
                owner_id=UUID(row["owner_id"]),
                name=row["name"],
                collection_name=row["collection_name"],
            )
            for row in rows
        ]

    def list_conversations(
        self,
        user_id: UUID,
    ) -> list[ConversationListItem]:
        with closing(
            sqlite3.connect(self.database_path)
        ) as connection:
            connection.row_factory = sqlite3.Row

            rows = connection.execute(
                """
                SELECT c.id, c.title, c.created_at, c.updated_at, c.source_snapshot_id,
                (
                    SELECT COUNT(*)
                    FROM conversation_members AS member
                    WHERE member.conversation_id = c.id
                ) AS member_count,
                (
                    SELECT COUNT(*)
                    FROM conversation_messages AS message
                    WHERE message.conversation_id = c.id
                    AND message.sequence > m.last_read_sequence
                ) AS unread_count
                FROM conversation_members AS m
                JOIN conversations AS c ON c.id = m.conversation_id
                WHERE m.user_id = ?
                ORDER BY c.updated_at DESC, c.id ASC
                """,
                (str(user_id),),
            ).fetchall()

            return [
                ConversationListItem.model_validate(dict(row))
                for row in rows
            ]

    def get(
        self,
        conversation_id: UUID,
        user_id: UUID,
    ) -> ConversationSummary | None:
        with closing(
            sqlite3.connect(self.database_path)
        ) as connection:
            connection.row_factory = sqlite3.Row

            row = connection.execute(
                """
                SELECT c.id, c.title, c.created_at, c.updated_at, c.source_snapshot_id,
                (
                    SELECT COUNT(*)
                    FROM conversation_members AS member
                    WHERE member.conversation_id = c.id
                ) AS member_count
                FROM conversations AS c
                JOIN conversation_members AS m
                    ON m.conversation_id = c.id
                WHERE c.id = ?
                  AND m.user_id = ?
                """,
                (str(conversation_id), str(user_id)),
            ).fetchone()

            if row is None:
                return None

            return ConversationSummary.model_validate(dict(row))

    def list_members(
        self,
        conversation_id: UUID,
        user_id: UUID,
    ) -> list[ConversationMemberSummary] | None:
        with closing(sqlite3.connect(self.database_path)) as connection:
            connection.row_factory = sqlite3.Row

            rows = connection.execute(
                """
                SELECT u.id, u.nickname
                FROM conversation_members AS viewer
                JOIN conversation_members AS member
                    ON member.conversation_id = viewer.conversation_id
                JOIN users AS u
                    ON u.id = member.user_id
                WHERE viewer.conversation_id = ?
                  AND viewer.user_id = ?
                ORDER BY member.joined_at, member.user_id
                """,
                (str(conversation_id), str(user_id)),
            ).fetchall()

            if not rows:
                return None

            return [
                ConversationMemberSummary.model_validate(dict(row))
                for row in rows
            ]

    def list_turn_revisions(self, user_id: UUID) -> dict[str, int]:
        with closing(sqlite3.connect(self.database_path)) as connection:
            rows = connection.execute(
                """
                SELECT c.id, c.turn_revision
                FROM conversation_members AS m
                JOIN conversations AS c ON c.id = m.conversation_id
                WHERE m.user_id = ?
                """,
                (str(user_id),),
            ).fetchall()

            return dict(rows)

    def mark_read(
        self,
        conversation_id: UUID,
        user_id: UUID,
        sequence: int,
    ) -> bool:
        conversation = str(conversation_id)
        member = str(user_id)

        with closing(sqlite3.connect(self.database_path)) as connection:
            connection.execute("BEGIN IMMEDIATE")

            row = connection.execute(
                """
                SELECT COALESCE((
                    SELECT MAX(message.sequence)
                    FROM conversation_messages AS message
                    WHERE message.conversation_id = membership.conversation_id
                ), 0)
                FROM conversation_members AS membership
                WHERE membership.conversation_id = ?
                AND membership.user_id = ?
                """,
                (conversation, member),
            ).fetchone()

            if row is None:
                return False

            if sequence < 0 or sequence > row[0]:
                raise ValueError("已读位置超出会话的消息范围。")

            connection.execute(
                """
                UPDATE conversation_members
                SET last_read_sequence = MAX(last_read_sequence, ?)
                WHERE conversation_id = ? AND user_id = ?
                """,
                (sequence, conversation, member),
            )

            connection.commit()
            return True

    def list_messages(
        self,
        conversation_id: UUID,
    ) -> list[ConversationMessage]:
        with closing(
            sqlite3.connect(self.database_path)
        ) as connection:
            rows = connection.execute(
                """
                SELECT message_json
                FROM conversation_messages
                WHERE conversation_id = ?
                ORDER BY sequence ASC
                """,
                (str(conversation_id),),
            ).fetchall()

            return [
                ConversationMessage.model_validate_json(row[0])
                for row in rows
            ]

    def invite_friend(
        self,
        conversation_id: UUID,
        inviter_id: UUID,
        recipient_id: UUID,
    ) -> None:
        conversation = str(conversation_id)
        inviter = str(inviter_id)
        recipient = str(recipient_id)

        with closing(sqlite3.connect(self.database_path)) as connection:
            connection.execute("BEGIN IMMEDIATE")

            owner = connection.execute(
                """
                SELECT c.source_snapshot_id
                FROM conversations AS c
                JOIN conversation_members AS m ON m.conversation_id = c.id
                WHERE c.id = ?
                AND m.user_id = ?
                AND m.role = 'owner'
                """,
                (conversation, inviter)
            ).fetchone()

            if owner is None:
                raise PermissionError("会话不存在或无权邀请。")

            if owner[0] is not None:
                raise ValueError("绑定源码版本的会话目前仅供所有者使用。")

            if inviter == recipient:
                raise ValueError("不能邀请自己。")


            first_user_id, second_user_id = sorted((inviter, recipient))

            friendship = connection.execute(
                """
                SELECT 1
                FROM friendships
                WHERE first_user_id = ?
                  AND second_user_id = ?
                """,
                (first_user_id, second_user_id),
            ).fetchone()

            if friendship is None:
                raise ValueError("只能邀请好友加入会话。")

            member = connection.execute(
                """
                SELECT 1
                FROM conversation_members
                WHERE conversation_id = ?
                  AND user_id = ?
                """,
                (conversation, recipient)
            ).fetchone()

            if member is not None:
                raise ValueError("该用户已是会话成员。")

            now = datetime.now(timezone.utc)
            created_at = now.isoformat()
            expires_at = (now + timedelta(days=7)).isoformat()

            connection.execute(
                """
                UPDATE conversation_invitations
                SET status = 'expired'
                WHERE conversation_id = ?
                  AND recipient_id = ?
                  AND status = 'pending'
                  AND expires_at <= ?
                """,
                (conversation, recipient, created_at)
            )

            connection.execute(
                """
                INSERT INTO conversation_invitations (
                    id, conversation_id, inviter_id, recipient_id,
                    status, created_at, expires_at
                )
                VALUES (?, ?, ?, ?, 'pending', ?, ?)
                ON CONFLICT(conversation_id, recipient_id)
                    WHERE status = 'pending'
                DO NOTHING
                """,
                (
                    str(uuid4()),
                    conversation,
                    inviter,
                    recipient,
                    created_at,
                    expires_at,
                ),
            )

            connection.commit()

    def list_incoming_invitations(
        self,
        recipient_id: UUID,
    ) -> list[IncomingConversationInvitation]:
        now = datetime.now(timezone.utc).isoformat()

        with closing(sqlite3.connect(self.database_path)) as connection:
            connection.row_factory = sqlite3.Row

            rows = connection.execute(
                """
                SELECT
                    i.id,
                    c.title AS conversation_title,
                    u.nickname AS inviter_nickname,
                    i.created_at,
                    i.expires_at
                FROM conversation_invitations AS i
                JOIN conversations AS c ON c.id = i.conversation_id
                JOIN users AS u ON u.id = i.inviter_id
                WHERE i.recipient_id = ?
                  AND i.status = 'pending'
                  AND i.expires_at > ?
                ORDER BY i.created_at DESC, i.id ASC
                """,
                (str(recipient_id), now),
            ).fetchall()

            return [
                IncomingConversationInvitation.model_validate(dict(row))
                for row in rows
            ]

    def accept_invitation(
        self,
        invitation_id: UUID,
        recipient_id: UUID,
    ) -> UUID | None:
        recipient = str(recipient_id)

        with closing(sqlite3.connect(self.database_path)) as connection:
            connection.row_factory = sqlite3.Row
            connection.execute("BEGIN IMMEDIATE")

            invitation = connection.execute(
                """
                SELECT i.conversation_id, i.inviter_id, i.status, i.expires_at
                FROM conversation_invitations AS i
                JOIN conversations AS c ON c.id = i.conversation_id
                WHERE i.id = ? AND i.recipient_id = ?
                """,
                (str(invitation_id), recipient),
            ).fetchone()

            if invitation is None:
                return None

            conversation = invitation["conversation_id"]
            conversation_id = UUID(conversation)

            if invitation["status"] == "accepted":
                member = connection.execute(
                    """
                    SELECT 1
                    FROM conversation_members
                    WHERE conversation_id = ? AND user_id = ?
                    """,
                    (conversation, recipient)
                ).fetchone()

                return conversation_id if member is not None else None

            now = datetime.now(timezone.utc).isoformat()

            if invitation["status"] != "pending" or invitation["expires_at"] <= now:
                return None

            inviter = invitation["inviter_id"]

            owner = connection.execute(
                """
                SELECT 1
                FROM conversation_members
                WHERE conversation_id = ?
                  AND user_id = ?
                  AND role = 'owner'
                """,
                (conversation, inviter),
            ).fetchone()

            first_user_id, second_user_id = sorted((inviter, recipient))
            friendship = connection.execute(
                """
                SELECT 1
                FROM friendships
                WHERE first_user_id = ? AND second_user_id = ?
                """,
                (first_user_id, second_user_id),
            ).fetchone()

            if owner is None or friendship is None:
                return None

            connection.execute(
                """
                INSERT INTO conversation_members (
                    conversation_id, user_id, role, joined_at
                )
                VALUES (?, ?, 'member', ?)
                ON CONFLICT(conversation_id, user_id) DO NOTHING
                """,
                (conversation, recipient, now),
            )

            connection.execute(
                """
                UPDATE conversation_invitations
                SET status = 'accepted', responded_at = ?
                WHERE id = ?
                """,
                (now, str(invitation_id)),
            )

            connection.execute(
                """
                UPDATE conversations
                SET turn_revision = turn_revision + 1
                WHERE id = ?
                """,
                (conversation,),
            )

            connection.commit()
            return conversation_id

    def decline_invitation(
        self,
        invitation_id: UUID,
        recipient_id: UUID,
    ) -> bool:
        now = datetime.now(timezone.utc).isoformat()

        with closing(sqlite3.connect(self.database_path)) as connection:
            cursor = connection.execute(
                """
                UPDATE conversation_invitations
                SET
                    status = 'declined',
                    responded_at = COALESCE(responded_at, ?)
                WHERE id = ?
                AND recipient_id = ?
                AND (
                    (status = 'pending' AND expires_at > ?)
                    OR status = 'declined'
                )
                """,
                (
                    now,
                    str(invitation_id),
                    str(recipient_id),
                    now,
                ),
            )

            connection.commit()
            return cursor.rowcount == 1