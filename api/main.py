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
# Upgrade S5: pre-flight test for content. Imported here, beside its one
# registration, so streams adding routers do not all edit the import above.
from api.routes import tenant_preflight  # noqa: E402

app.include_router(tenant_preflight.router, prefix="/api")
