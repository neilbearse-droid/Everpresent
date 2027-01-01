from functools import lru_cache

from pydantic import AliasChoices, Field
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", env_file_encoding="utf-8", extra="ignore")

    env: str = "dev"
    database_url: str = "postgresql+psycopg://everpresent:everpresent@localhost:5432/everpresent"
    redis_url: str = "redis://localhost:6379/0"

    # Clerk. The publishable key is public; the secret key and JWKS URL are
    # required for any authenticated route to succeed.
    clerk_secret_key: str = ""
    clerk_publishable_key: str = ""
    clerk_jwks_url: str = ""
    clerk_api_base: str = "https://api.clerk.com/v1"

    # The email that gets superadmin on seed; the Clerk user id is linked on
    # that user's first authenticated request.
    superadmin_email: str = ""

    # Raw-payload storage: "file" (VPS shared volume) or "db" (Postgres, for
    # managed hosts like Render where services can't share a disk).
    storage_backend: str = "file"
    raw_storage_dir: str = "/data/raw"

    # Measured surface: OpenAI Responses API (Mode A, §6.1). The key is a
    # deployment secret; absence disables real runs, never CI tests.
    openai_api_key: str = ""
    openai_model: str = "gpt-6.2-sol"
    openai_concurrency: int = 4
    openai_timeout_s: float = 90.0

    # Additional Mode A (API) measured surfaces. Each is a real consumer-facing
    # answer engine called over its own HTTP API — measured surfaces, not
    # utility LLM calls, so they intentionally sit outside engine/llm's
    # allowlist router (§6.1). A surface with no key configured is skipped with
    # a clear reason, never a crash. Concurrency is shared across all Mode A
    # providers via openai_concurrency.
    perplexity_api_key: str = ""
    # Agent API slug (Sonar chat completions retired 2026-09-27). Bare legacy
    # names like "sonar" are still accepted and mapped by the adapter.
    perplexity_model: str = "perplexity/sonar"
    perplexity_timeout_s: float = 90.0

    anthropic_api_key: str = ""
    # A real consumer-facing Claude model (what claude.ai serves), NOT a
    # build-time-only model. The §4 runtime-model ban is enforced by the policy
    # test, which scans this file for forbidden model substrings.
    claude_model: str = "claude-sonnet-5-5"
    claude_timeout_s: float = 90.0

    # Meta AI via the Meta Model API (Muse Spark, the model behind the Meta AI
    # app). Never a "-contributor" model: those let Meta train on the prompts.
    meta_api_key: str = ""
    meta_model: str = "muse-spark-1.3"
    meta_timeout_s: float = 90.0

    # Governed utility-LLM models (engine/llm router). Must be in
    # RUNTIME_LLM_ALLOWLIST and in the tenant's approved_utility_models before a
    # call runs. Extraction uses the cheap bulk model; drafting uses the
    # stronger one. Per-call cost accrues to the run and the monthly cap.
    utility_model_extract: str = "claude-haiku-4-5-20251001"
    utility_model_draft: str = "claude-sonnet-4-6"
    utility_llm_timeout_s: float = 60.0
    # Per-call cost estimate for the answer reader, booked to the run and the
    # cap. The reading is longer than the names-only reply it replaced: about
    # 1,500 tokens in (the answer plus the tracked names) and up to 500 out,
    # at the extract model's $1 / $5 per million. Kept on the high side.
    utility_extract_cost_usd: float = 0.005
    # Estimated per-draft cost (Sonnet, ~2k in / up to 1.6k out), booked to
    # the spend ledger so the monthly cap sees drafting.
    utility_draft_cost_usd: float = 0.03
    # Per-tenant ceiling on draft generations per rolling hour.
    content_drafts_per_hour: int = 30

    gemini_api_key: str = ""
    gemini_model: str = "gemini-4-hydrogen"
    gemini_timeout_s: float = 90.0

    # Mode B scraping (§6.2): conservative by default, sequential per surface.
    chatgpt_web_rate_per_min: float = 4.0
    chatgpt_web_headless: bool = True
    chatgpt_web_timeout_s: float = 240.0
    # Set when the container pre-installs a Chromium outside playwright's
    # bundled path.
    playwright_chromium_path: str = ""
    perplexity_web_rate_per_min: float = 4.0
    # Microsoft Copilot consumer web (§6.2). Bing-index-driven, browser-only.
    copilot_web_rate_per_min: float = 4.0
    copilot_web_timeout_s: float = 240.0

    # Anti-blocking (§SCRAPING_V3). All vendor-neutral and off by default —
    # stealth hardening is free and always on; proxy and managed-browser
    # layers activate only when their env is set.
    scrape_stealth: bool = True
    # Abort image/media/font requests during scrapes — pure proxy-byte savings
    # (§SCRAPING_V3 cost), roughly halving GB/scrape. Off only if a surface
    # somehow needs media to render its answer text.
    scrape_block_assets: bool = True
    # A single proxy URL (http://user:pass@host:port). Used for any country
    # unless the map overrides it. Empty = no proxy (direct, as today).
    scrape_proxy_url: str = ""
    # JSON object mapping country code -> proxy URL, for residential
    # geo-targeting. Selection: map[country] -> proxy_url -> none.
    scrape_proxy_map: dict[str, str] = Field(default_factory=dict)
    # A managed scraping browser CDP endpoint (Layer 3). When set, adapters
    # connect over CDP instead of launching local Chromium; the provider
    # handles proxy + captcha. Use only if a surface blocks through the proxy.
    scrape_cdp_endpoint: str = ""

    # Google AIO capture (§6.3). Provider "direct" scrapes the SERP;
    # "serpapi" uses the JSON fallback when the key is set.
    google_aio_rate_per_min: float = 6.0
    google_aio_provider: str = "direct"
    google_aio_timeout_s: float = 120.0
    # Google AI Mode (SerpApi engine=google_ai_mode; uses SERPAPI_KEY).
    google_ai_mode_rate_per_min: float = 6.0
    google_ai_mode_timeout_s: float = 120.0
    # Brave Search API: is each of the brand's own cited pages in Brave's
    # index? (Claude's web search runs on Brave.) Empty = check skipped.
    brave_search_api_key: str = Field(
        default="", validation_alias=AliasChoices("BRAVE_SEARCH_API_KEY", "brave_search_api_key")
    )
    # SERP_API_KEY is accepted too: it's the spelling people naturally type.
    serpapi_key: str = Field(
        default="", validation_alias=AliasChoices("SERPAPI_KEY", "SERP_API_KEY", "serpapi_key")
    )

    # Mode B cost governance (§9): scraping and SerpApi spend the monthly cap
    # governs alongside token spend. Estimates for cap enforcement, not billing
    # truth — reconcile against the provider dashboards and tune.
    serpapi_cost_per_search: float = 0.0075  # SerpApi ~$5-7.5 / 1k searches
    scrape_cost_per_page_usd: float = 0.02   # residential proxy + compute / page

    # Nightly page crawl (§cost). Third-party cited pages are re-read at most
    # this often by the nightly pass (own and rival pages stay nightly: page
    # changes are dated from them). 0 = every night.
    page_crawl_third_party_days: int = 7
    # Tenants with no run in this many days are left out of the nightly crawl.
    page_crawl_idle_days: int = 30
    # A Brave index lookup is reused this long before it is bought again.
    brave_recheck_days: int = 7
    # Estimates booked to the spend ledger per proxied page fetch (plain HTML,
    # far lighter than a browser scrape) and per Brave Search API query.
    crawl_proxy_cost_per_page_usd: float = 0.002
    brave_cost_per_query_usd: float = 0.005

    # Notifications (M5): run-completion reports by email. Unset host = skip.
    smtp_host: str = ""
    smtp_port: int = 587
    smtp_user: str = ""
    smtp_password: str = ""
    smtp_from: str = "reports@everpresent.local"
    smtp_starttls: bool = True

    # Waitlist signups (m40): comma-separated recipients for the "someone
    # joined" email. Empty falls back to superadmin_email; with no SMTP host
    # configured the signup is still saved and the email is skipped.
    waitlist_notify_emails: str = ""

    # GA4 outcome attribution (panel #6). Reuses google_service_account_json
    # below; the SA must be granted Viewer on each tenant's GA4 property.
    # Lookback window pulled on each nightly refresh.
    ga4_lookback_days: int = 28

    # Diagnosis-twin cache (§cost): the training-only (nosearch) variant
    # measures model knowledge, which is frozen between model snapshots —
    # reuse a recent twin for the same (query, surface, model) instead of
    # re-buying it every run. 0 disables the cache (always refresh).
    diagnosis_refresh_days: int = 30
    # A twin whose serving model is on record is kept until the engine
    # reports a different model, and at most this long (the backstop for a
    # provider that changes a model without renaming it).
    diagnosis_max_age_days: int = 90

    # Natural search-routing probe (§AEO-plan M2). OpenAI's search variant is
    # forced (to guarantee citations), so it can't reveal whether a prompt
    # would trigger search on its own. This runs an un-forced probe on a
    # deterministic fraction of queries to map routing without doubling cost.
    # 0 disables it (default); 1.0 probes every query. Enabled in production via
    # render.yaml (NATURAL_PROBE_FRACTION) so it's an explicit, costed opt-in.
    # A plan can set its own fraction (api.plans: Diagnose and above probe a
    # rotating third); this is the fallback for plans that don't.
    natural_probe_fraction: float = 0.0

    # Fan-out re-probe freshness (§FANOUT_SCORECARD M25b). A shard re-probed
    # within this many days carries its presence forward instead of being
    # re-bought, so the per-run ceiling rotates coverage across the shard set.
    fanout_reprobe_ttl_days: int = 7

    # BigQuery mirror (§5.3). Unset project = mirror disabled.
    bigquery_project: str = ""
    bigquery_dataset: str = "everpresent_v3"
    # Path to the service-account JSON key file (mounted secret).
    google_service_account_json: str = ""
    mirror_hour_utc: int = 9


@lru_cache
def get_settings() -> Settings:
    return Settings()
