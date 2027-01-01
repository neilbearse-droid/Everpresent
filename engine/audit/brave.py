"""Does Brave Search return a page when asked for its own URL?

Claude's web search runs on Brave (Anthropic's subprocessor list, March
2025), and Brave's crawler follows Googlebot's robots rules rather than
advertising its own user agent. So whether Brave holds a page bears on
whether Claude can find it. Brave's Search API has no index lookup, so this
is one ordinary search per page: the page's own URL as the query, matched
against the result URLs with scheme, www and trailing slash ignored.

That is a search, not an index test. A page Brave holds can still be left
out of the ten results for its URL, so False means "Brave didn't return it
for this search", never "Brave doesn't have it". Wording built on this
result has to say the former."""

from __future__ import annotations

from urllib.parse import urlsplit

import httpx

API_URL = "https://api.search.brave.com/res/v1/web/search"
TIMEOUT_S = 10.0


def normalize_url(url: str) -> str:
    parts = urlsplit((url or "").strip())
    host = (parts.hostname or "").lower().removeprefix("www.")
    path = (parts.path or "/").rstrip("/") or "/"
    return f"{host}{path}".lower()


def brave_indexed(api_key: str, url: str, client: httpx.Client | None = None) -> bool | None:
    """True if Brave returns the page for a query of its own URL, False if the
    query succeeds without it, None when the check couldn't run (no key, an
    API error, a rate limit). The name is historical: the stored feature is
    `brave_indexed`, but False is "not returned", not "not indexed"."""
    if not api_key or not url:
        return None
    own = client is None
    c = client or httpx.Client(timeout=TIMEOUT_S)
    try:
        resp = c.get(
            API_URL,
            params={"q": url, "count": 10},
            headers={"Accept": "application/json", "X-Subscription-Token": api_key},
        )
        if resp.status_code != 200:
            return None
        results = ((resp.json() or {}).get("web") or {}).get("results") or []
    except (httpx.HTTPError, ValueError):
        return None
    finally:
        if own:
            c.close()
    want = normalize_url(url)
    return any(normalize_url(str(r.get("url") or "")) == want for r in results)
