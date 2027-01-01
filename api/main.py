from fastapi import FastAPI

from api.routes import admin, health, ingest, me, tenant, waitlist

# Schema is managed by Alembic (`alembic upgrade head`, run by the deploy
# script before the stack comes up); the app never create_all's in prod.
app = FastAPI(title="EverPresent v3")
app.include_router(health.router, prefix="/api")
app.include_router(me.router, prefix="/api")
app.include_router(tenant.router, prefix="/api")
app.include_router(admin.router, prefix="/api")
app.include_router(ingest.router, prefix="/api")
app.include_router(waitlist.router, prefix="/api")
# Stream S6 (recommendations that learn): the track record routes.
from api.routes import tenant_learning  # noqa: E402

app.include_router(tenant_learning.router, prefix="/api")
# Upgrade S2 (analysis): the Analysis screen's read. Imported here so the
# whole addition is one block.
from api.routes import tenant_analysis  # noqa: E402

app.include_router(tenant_analysis.router, prefix="/api")
# Upgrade S4 (discovery): client suggestions and the operator's approvals.
from api.routes import tenant_discovery  # noqa: E402

app.include_router(tenant_discovery.router, prefix="/api")
# Upgrade S5: pre-flight test for content. Imported here, beside its one
# registration, so streams adding routers do not all edit the import above.
from api.routes import tenant_preflight  # noqa: E402

app.include_router(tenant_preflight.router, prefix="/api")
# Upgrade S1 (answer reader): /api/tenant/reader and its admin agreement read.
from api.routes import tenant_reader  # noqa: E402

app.include_router(tenant_reader.router, prefix="/api")

# Upgrade S3: programmatic access. The public read-only API (/api/v1), the
# MCP endpoint (/api/mcp) and the Settings routes that manage tokens and
# alert webhooks.
from api import mcp_server  # noqa: E402
from api.routes import public_api, tenant_access  # noqa: E402

app.include_router(public_api.router, prefix="/api")
app.include_router(mcp_server.router, prefix="/api")
app.include_router(tenant_access.router, prefix="/api")
