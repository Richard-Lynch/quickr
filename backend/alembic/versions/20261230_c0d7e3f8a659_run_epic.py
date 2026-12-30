"""run epic: the ``mark`` and ``exclude`` run event types, the new run event fields and
``entries.excluded`` (docs/specs/run-epic.md §1.1)

Revision ID: c0d7e3f8a659
Revises: b9c6d2e7f548
Create Date: 2026-12-30 10:00:00.000000

"""

from collections.abc import Sequence

import sqlalchemy as sa

from alembic import op

# revision identifiers, used by Alembic.
revision: str = "c0d7e3f8a659"
down_revision: str | Sequence[str] | None = "b9c6d2e7f548"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

_EVENT_COLUMNS: tuple[tuple[str, sa.types.TypeEngine[object]], ...] = (
    ("lap_type", sa.Text()),  # lap only
    ("label", sa.Text()),  # mark only
    ("kind", sa.Text()),  # mark only
    ("excluded", sa.Boolean()),  # exclude only
    ("gap", sa.Text()),  # reopen only
    ("auto", sa.Boolean()),  # stop only, set by the server
)


def upgrade() -> None:
    # A value added inside a transaction can't be used until it commits, and env.py runs every
    # migration in one transaction: commit it on its own (the bb9d821fe436 pattern).
    with op.get_context().autocommit_block():
        op.execute("ALTER TYPE run_event_type ADD VALUE IF NOT EXISTS 'mark'")
        op.execute("ALTER TYPE run_event_type ADD VALUE IF NOT EXISTS 'exclude'")

    for name, kind in _EVENT_COLUMNS:
        op.add_column("run_events", sa.Column(name, kind, nullable=True))
    # Nothing stored is rewritten: every existing entry reads as not excluded.
    op.add_column(
        "entries", sa.Column("excluded", sa.Boolean(), server_default=sa.text("false"), nullable=False)
    )
    op.create_index("ix_entries_topic_excluded", "entries", ["topic_id", "excluded"])


def downgrade() -> None:
    # Postgres can't drop enum values, so 'mark' and 'exclude' stay in run_event_type (as
    # b9c6d2e7f548 keeps 'move'). Their rows go: the older fold refuses a type it doesn't know.
    op.execute("DELETE FROM run_events WHERE type::text IN ('mark', 'exclude')")
    op.drop_index("ix_entries_topic_excluded", table_name="entries")
    op.drop_column("entries", "excluded")
    for name, _ in reversed(_EVENT_COLUMNS):
        op.drop_column("run_events", name)
