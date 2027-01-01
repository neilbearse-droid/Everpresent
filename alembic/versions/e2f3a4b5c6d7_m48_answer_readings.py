"""m48 answer_readings: the structured reading of an answer (who is
recommended, listed or warned against, and in what order), one row per result

Revision ID: e2f3a4b5c6d7
Revises: d1e2f3a4b5c6
"""

import sqlalchemy as sa
import sqlmodel

from alembic import op

revision = "e2f3a4b5c6d7"
down_revision = "d1e2f3a4b5c6"
branch_labels = None
depends_on = None

_STR = sqlmodel.sql.sqltypes.AutoString


def upgrade() -> None:
    op.create_table(
        "answer_readings",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("result_id", sa.Integer(), sa.ForeignKey("results.id"), nullable=False),
        sa.Column("tenant_id", sa.Integer(), sa.ForeignKey("tenants.id"), nullable=False),
        sa.Column("reader_version", _STR(), nullable=False, server_default=""),
        sa.Column("brands", sa.JSON(), nullable=False, server_default=sa.text("'[]'")),
        sa.Column("top_pick", _STR(), nullable=False, server_default=""),
        sa.Column("created_at", sa.DateTime(), nullable=False),
    )
    op.create_index("ix_answer_readings_result_id", "answer_readings", ["result_id"],
                    unique=True)
    op.create_index("ix_answer_readings_tenant_id", "answer_readings", ["tenant_id"])


def downgrade() -> None:
    op.drop_table("answer_readings")
