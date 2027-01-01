"""m49 programmatic access: api_tokens and webhook_endpoints

api_tokens holds the read-only tokens for the public API and the MCP
endpoint (digest only); webhook_endpoints is where a tenant's alerts are
posted after a run.

Revision ID: f3a4b5c6d7e8
Revises: e2f3a4b5c6d7
"""

import sqlalchemy as sa
import sqlmodel

from alembic import op

revision = "f3a4b5c6d7e8"
down_revision = "e2f3a4b5c6d7"
branch_labels = None
depends_on = None

_STR = sqlmodel.sql.sqltypes.AutoString


def _str(name: str, default: str = "") -> sa.Column:
    return sa.Column(name, _STR(), nullable=False, server_default=default)


def upgrade() -> None:
    op.create_table(
        "api_tokens",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("tenant_id", sa.Integer(), sa.ForeignKey("tenants.id"), nullable=False),
        _str("name"),
        sa.Column("token_hash", _STR(), nullable=False),
        _str("prefix"),
        sa.Column("created_at", sa.DateTime(), nullable=False),
        _str("created_by"),
        sa.Column("last_used_at", sa.DateTime(), nullable=True),
        sa.Column("revoked_at", sa.DateTime(), nullable=True),
    )
    op.create_index("ix_api_tokens_tenant_id", "api_tokens", ["tenant_id"])
    op.create_index("ix_api_tokens_token_hash", "api_tokens", ["token_hash"], unique=True)

    op.create_table(
        "webhook_endpoints",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("tenant_id", sa.Integer(), sa.ForeignKey("tenants.id"), nullable=False),
        sa.Column("url", _STR(), nullable=False),
        _str("kind", "json"),
        _str("secret"),
        sa.Column("events", sa.JSON(), nullable=False, server_default=sa.text("'[\"alerts\"]'")),
        sa.Column("active", sa.Boolean(), nullable=False, server_default=sa.true()),
        sa.Column("created_at", sa.DateTime(), nullable=False),
        _str("last_status"),
        sa.Column("last_delivered_at", sa.DateTime(), nullable=True),
    )
    op.create_index("ix_webhook_endpoints_tenant_id", "webhook_endpoints", ["tenant_id"])


def downgrade() -> None:
    op.drop_table("webhook_endpoints")
    op.drop_table("api_tokens")
