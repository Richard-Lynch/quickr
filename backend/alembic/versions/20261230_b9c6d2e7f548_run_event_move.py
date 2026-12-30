"""lap-move Phase B: ``run_events.to_at``, a ``move``'s new boundary instant, and the
``move`` run event type (docs/specs/lap-move.md §3.2)

Revision ID: b9c6d2e7f548
Revises: a8b5c1d6e437
Create Date: 2026-11-29 18:00:00.000000

Renumbered from ``a8b5c1d6e437`` when main's feedback migration took that id first; it now
follows feedback.

"""

from collections.abc import Sequence

import sqlalchemy as sa

from alembic import op

# revision identifiers, used by Alembic.
revision: str = "b9c6d2e7f548"
down_revision: str | Sequence[str] | None = "a8b5c1d6e437"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    # A value added inside a transaction can't be used until it commits, and env.py runs every
    # migration in one transaction: commit it on its own (the bb9d821fe436 pattern).
    with op.get_context().autocommit_block():
        op.execute("ALTER TYPE run_event_type ADD VALUE IF NOT EXISTS 'move'")

    # move: the boundary's new instant (null for every other type).
    op.add_column("run_events", sa.Column("to_at", sa.DateTime(timezone=True), nullable=True))


def downgrade() -> None:
    # Postgres can't drop enum values, so 'move' stays in run_event_type (as e6f3a9b4c215 keeps
    # 'reopen' and 'remove').
    op.drop_column("run_events", "to_at")
