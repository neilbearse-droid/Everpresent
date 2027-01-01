"""m51 pre-flight tests: a client's text tried against the pages engines
already cite for a question, before it ships

Revision ID: b5c6d7e8f9a0
Revises: a4b5c6d7e8f9
"""

import sqlalchemy as sa
import sqlmodel

from alembic import op

revision = "b5c6d7e8f9a0"
down_revision = "a4b5c6d7e8f9"
branch_labels = None
depends_on = None

_STR = sqlmodel.sql.sqltypes.AutoString


def _json(name: str, default: str) -> sa.Column:
    return sa.Column(name, sa.JSON(), nullable=False, server_default=sa.text(f"'{default}'"))


def _str(name: str, default: str = "") -> sa.Column:
    return sa.Column(name, _STR(), nullable=False, server_default=default)


def upgrade() -> None:
    op.create_table(
        "preflight_tests",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("tenant_id", sa.Integer(), sa.ForeignKey("tenants.id"), nullable=False),
        sa.Column("draft_id", sa.Integer(), nullable=True),
        _str("question"),
        _str("candidate_text"),
        _str("current_url"),
        _json("rivals", "[]"),
        _str("status", "queued"),
        _str("error"),
        _json("summary", "{}"),
        _json("trials", "[]"),
        sa.Column("cost_usd", sa.Float(), nullable=False, server_default="0"),
        sa.Column("created_at", sa.DateTime(), nullable=False),
        sa.Column("finished_at", sa.DateTime(), nullable=True),
        _str("created_by"),
    )
    op.create_index("ix_preflight_tests_tenant_id", "preflight_tests", ["tenant_id"])
    op.create_index("ix_preflight_tests_draft_id", "preflight_tests", ["draft_id"])
    op.create_index("ix_preflight_tests_status", "preflight_tests", ["status"])
    op.create_index("ix_preflight_tests_created_at", "preflight_tests", ["created_at"])


def downgrade() -> None:
    op.drop_table("preflight_tests")
