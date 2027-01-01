# EverPresent v3

Multi-tenant SaaS for Generative Engine Optimization: measure how visible a
brand is inside AI-generated answers across surfaces and personas, compare
against competitors, and prescribe actions.

Monorepo layout:

| Path | What |
|---|---|
| `app/` | Next.js frontend (Tailwind, Clerk auth) |
| `api/` | FastAPI backend (SQLModel on Postgres) |
| `engine/` | Measurement engine: retrieval, classification, scoring, LLM router |
| `worker/` | RQ workers: API-mode jobs and the Playwright scrape worker |
| `infra/` | Docker Compose, Caddy, deploy script |

## Runtime model policy

`claude-fable-5` (and any Mythos-class model) is a **build-time tool only** and
must never appear in runtime configuration. The allowlist lives in
`engine/llm/policy.py`; `tests/test_llm_policy.py` is a merge blocker that
fails the suite if a forbidden model string reaches any runtime config.

## Local development

```bash
# Backend
python -m venv .venv && .venv/bin/pip install -e ".[dev]"
.venv/bin/alembic upgrade head                   # schema (needs DATABASE_URL, see .env.example)
.venv/bin/python -m api.seed                     # superadmin + launch tenants
.venv/bin/uvicorn api.main:app --reload          # http://localhost:8000/api/health

# Frontend (proxies /api to localhost:8000)
cd app && npm install && npm run dev             # http://localhost:3000

# Checks (same as CI)
.venv/bin/ruff check . && .venv/bin/pyright && .venv/bin/pytest
cd app && npm run typecheck && npm run build && npx playwright test
```

Postgres/Redis for local dev: `docker compose -f infra/docker-compose.yml up postgres redis`.
Tests need neither (they run on in-memory SQLite). CI also runs them against a
Postgres built by `alembic upgrade head`; to do the same locally:
`DATABASE_URL=$PG alembic upgrade head && TEST_DATABASE_URL=$PG pytest`.

Health: `/api/health` is liveness only (Render's deploy gate). `/api/health/deep`
checks the database, Redis, both worker queues and the scheduler, and returns 503
if any is down; point an uptime monitor at it. The same checks appear as the
System row on each tenant's admin page.

## Deploying

Two supported paths:

- **Managed (Render)** — no server to run. Connect the repo, Render reads
  `render.yaml`, done. Best for a solo operator; ~$55/mo. Walkthrough:
  `RENDER_DEPLOY.md` (+ `CLERK_SETUP.md`, `LAUNCH.md`). Raw payloads live in
  Postgres (`STORAGE_BACKEND=db`) since managed services can't share a disk.
- **Single VPS (Docker Compose)** — cheaper (~$15–25/mo), you run the box.
  Steps below. Raw payloads use a shared volume (`STORAGE_BACKEND=file`,
  default).

### Single VPS (Docker Compose)

One-time:

1. Create a Clerk application (invite-only: disable public sign-ups), enable
   **Organizations**, and copy the publishable key, secret key, and JWKS URL.
2. Point DNS at the VPS; install Docker + the compose plugin.
3. `DEPLOY_HOST=user@vps ./infra/deploy.sh bootstrap`, then fill in
   `/opt/everpresent/.env` from `.env.example`.

Every deploy after that:

```bash
DEPLOY_HOST=user@vps ./infra/deploy.sh
```

The deploy script builds images, runs `alembic upgrade head`, brings the stack
up, and runs the idempotent seed (`python -m api.seed`): the superadmin row
for `SUPERADMIN_EMAIL` (Clerk account linked on first login) plus the two
launch tenants (`smith`, `greenshield`) with their `seeds/*.yaml` configs.

## Landing page and waitlist

`/` is the public site for everpresent.io: black, white and orange, with the
waitlist form in the hero and again at the foot. A signup (name, email, title,
company, industry) posts through a server action to `POST /api/waitlist` and
lands in `waitlist_signups` with a status of `new`. Superadmins work the queue
at **/admin/waitlist** (status, note, CSV export).

Optional env: `WAITLIST_NOTIFY_EMAILS` (comma separated; falls back to
`SUPERADMIN_EMAIL`) emails you on each signup when SMTP is configured, and
`SITE_URL` sets the canonical URL used by `robots.txt` and `sitemap.xml`.

## Tenancy

Clerk organizations map one-to-one to tenants. The API resolves the tenant
from the session token's org claim only — never from a request parameter —
and `tests/test_tenancy.py` is the merge-blocking proof that cross-tenant
reads fail. To wire a tenant up: create the org in Clerk, invite members,
then paste the `org_…` id into the tenant's admin page.

## API and MCP access

A tenant can read its own numbers from outside the app. Everything here is
read-only and scoped to one tenant by the token; no response carries a cost,
a spend figure, a price or a model tier.

**Tokens.** Made in Settings → Access (at most 10 active per account). A
token is shown once and stored as a SHA-256 digest; revoking it takes effect
on the next request. Send it as `Authorization: Bearer <token>`. Each token
is limited to 120 requests a minute; the counter is kept per API process, so
it protects the database from a runaway script and is not a security
boundary.

**REST**, under `/api/v1` (code: `api/routes/public_api.py`, reads in
`api/access_service.py`):

| Route | What it returns |
| --- | --- |
| `GET /v1/summary` | The headline mention rate with its range and change verdict, overall and per engine |
| `GET /v1/engines` | Each engine in full, including how often it searched |
| `GET /v1/questions` | The mention rate per question, overall and per engine |
| `GET /v1/recommendations` | The ranked list with evidence grade and status (`status=all` adds closed plays) |
| `GET /v1/proof` | Each fix as an experiment, with its verdict |
| `GET /v1/runs` | Recent runs (`limit`, up to 100) |
| `GET /v1/answers` | Answer rows: question, engine, persona, variant, time, brands named. `run_id`, `limit` (up to 500), `cursor`; follow `next_cursor` until it is null. Not the answer text or the provider payload |
| `GET /v1/citations` | Cited domains and pages, and domains read but not cited |

`summary`, `engines`, `questions`, `answers` and `citations` take the
dashboard's `start` and `end` (inclusive ISO dates); a date that cannot be
read is a 422, not a silently dropped filter. A rate with no answers behind
it is `null`, never 0.

```
curl -H "Authorization: Bearer $TOKEN" https://<your address>/api/v1/summary
```

**MCP**, at `POST /api/mcp` (`api/mcp_server.py`): a small Model Context
Protocol server for AI assistants, with the same token and eight tools that
mirror the routes above (`get_summary`, `list_engines`, `list_questions`,
`get_recommendations`, `get_proof`, `list_runs`, `list_answers`,
`list_citations`). It is stateless JSON-RPC 2.0 over HTTP with plain JSON
responses and no event stream. **It was written from memory of the protocol
and has not been verified against a real MCP client.** It is deliberately
small so that anything a client rejects is easy to correct; test it with the
assistant you mean to use before offering it to a client.

**Alert webhooks.** Also in Settings → Access (at most 5 per account). After
a run that has alerts, they are posted with the headline line and, when
`SITE_URL` is set, a link to the dashboard. A "slack" webhook receives
`{"text": ...}`; a "json" webhook receives the alerts as data with an
`X-EverPresent-Signature: sha256=<hex>` header, the HMAC-SHA256 of the exact
body keyed with the secret shown when the webhook was added. Addresses must
be https and resolve to a public address, checked when saved and again on
every delivery; redirects are not followed. Five-second timeout, two
attempts; a failure is written to the webhook's last status and never fails
the run (`api/webhooks.py`).

## What the product does today

The history of how it got here, decision by decision, is in `DECISIONS.md`
(newest first). This is the short version of what exists now.

**Measurement.** On a schedule (three times a week by default) each active
question is put to every engine the account has switched on: the API engines
(ChatGPT, Claude, Gemini, Perplexity, Meta AI) from the `worker`, and the
browser surfaces (ChatGPT, Perplexity and Copilot on the web, Google AI
Overviews and AI Mode) from the Playwright scrape worker. Answers, citations
and the raw payloads are stored. The headline is the share of answers that
name the brand, with its range and a test of whether it has really changed;
behind it sit share of voice against the competitors, per-engine and
per-persona rates, and the sub-searches the engines ran.

**Diagnosis.** For each question and engine the product says why the brand
is missing: whether the engine searched or answered from memory, which pages
it read and cited, whether the brand's own pages are reachable and fit to be
cited, and where an answer states something that contradicts the account's
fact sheet (clients keep that fact sheet themselves, on the Branded questions
screen).

**Recommendations with graded evidence.** One ranked list of jobs, each with
who has to act, the projected impact, and how strong the evidence behind the
advice is. Outside claims in client-facing text come only from
`api/evidence.py`, which `tests/test_evidence.py` guards. On the plans that
include diagnosis, a job can carry a generated brief or corrective draft;
drafts are saved and listed on the Drafts screen.

**Fix experiments.** Marking a job done logs what shipped, where and when.
Later runs compare the questions the fix targeted with the ones left alone,
and the change is shown against that control, or as not enough data yet.

**Bot analytics.** Uploaded or pushed access logs are reduced to AI-bot hits
(nothing about human visitors is kept) to show which crawlers read which
pages, and which pages are read but never cited. With GA4 connected, visits
and conversions referred by AI answers sit beside the mention rates.

**Reports.** A branded PDF, an Excel workbook and two CSVs, downloadable on
demand for the date range on screen, and a short email after each run that
leads with the headline, what changed and the top three jobs, with the PDF
and CSV attached. A nightly BigQuery mirror of run metadata is optional.

Plans (`api/plans.py`) cap questions, personas, engines and run frequency and
decide whether diagnosis is included; a per-account monthly spend cap is
enforced before every provider call. Optional env: `SMTP_*` for email,
`SITE_URL` on the worker for the dashboard link in that email, `BIGQUERY_*`
plus a service-account JSON for the mirror.
