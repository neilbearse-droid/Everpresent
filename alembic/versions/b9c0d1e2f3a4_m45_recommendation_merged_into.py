"""m45 recommendations gain merged_into: a play that describes the same job
as another (the same page, the same wrong fact) is carried on that play's
card and hidden from the list while both are open

Revision ID: b9c0d1e2f3a4
Revises: a8b9c0d1e2f3
"""

import sqlalchemy as sa
import sqlmodel

from alembic import op

revision = "b9c0d1e2f3a4"
down_revision = "a8b9c0d1e2f3"
branch_labels = None
depends_on = None

_STR = sqlmodel.sql.sqltypes.AutoString


def upgrade() -> None:
    with op.batch_alter_table("recommendations") as batch:
        batch.add_column(sa.Column("merged_into", _STR(), nullable=False, server_default=""))


def downgrade() -> None:
    with op.batch_alter_table("recommendations") as batch:
        batch.drop_column("merged_into")
