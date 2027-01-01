"""m50 tracking suggestions: questions and rivals a client should be tracking,
questions worth pausing, and the client's own requests, each approved by the
operator

Revision ID: a4b5c6d7e8f9
Revises: f3a4b5c6d7e8
"""

import sqlalchemy as sa
import sqlmodel

from alembic import op

revision = "a4b5c6d7e8f9"
down_revision = "f3a4b5c6d7e8"
branch_labels = None
depends_on = None

_STR = sqlmodel.sql.sqltypes.AutoString


def upgrade() -> None:
    op.create_table(
        "tracking_suggestions",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("tenant_id", sa.Integer(), sa.ForeignKey("tenants.id"), nullable=False),
        sa.Column("kind", _STR(), nullable=False),
        sa.Column("text", _STR(), nullable=False),
        sa.Column("key", _STR(), nullable=False),
        sa.Column("evidence", sa.JSON(), nullable=False, server_default=sa.text("'{}'")),
        sa.Column("score", sa.Float(), nullable=False, server_default="0"),
        sa.Column("status", _STR(), nullable=False, server_default="suggested"),
        sa.Column("requested_by", _STR(), nullable=True),
        sa.Column("decided_by", _STR(), nullable=True),
        sa.Column("created_at", sa.DateTime(), nullable=False),
        sa.Column("decided_at", sa.DateTime(), nullable=True),
        sa.UniqueConstraint("tenant_id", "kind", "key", name="uq_tracking_suggestion_key"),
    )
    op.create_index("ix_tracking_suggestions_tenant_id", "tracking_suggestions", ["tenant_id"])
    op.create_index("ix_tracking_suggestions_kind", "tracking_suggestions", ["kind"])
    op.create_index("ix_tracking_suggestions_status", "tracking_suggestions", ["status"])


def downgrade() -> None:
    op.drop_table("tracking_suggestions")
