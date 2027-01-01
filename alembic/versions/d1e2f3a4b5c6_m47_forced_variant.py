"""m47 resultvariant enum value 'forced' (forced-search diagnostic answers)

results.variant is a native Postgres enum (created in m3), so the 'forced'
variant needs ALTER TYPE ... ADD VALUE, run outside a transaction. SQLite
stores enums as strings and needs nothing.

Revision ID: d1e2f3a4b5c6
Revises: c0d1e2f3a4b5
"""

from alembic import op

revision = "d1e2f3a4b5c6"
down_revision = "c0d1e2f3a4b5"
branch_labels = None
depends_on = None


def upgrade() -> None:
    if op.get_bind().dialect.name != "postgresql":
        return
    with op.get_context().autocommit_block():
        op.execute("ALTER TYPE resultvariant ADD VALUE IF NOT EXISTS 'forced'")


def downgrade() -> None:
    # Postgres can't drop an enum value; an unused 'forced' label is harmless.
    pass
