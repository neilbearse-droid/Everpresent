import { auth } from "@clerk/nextjs/server";

const API_ORIGIN = process.env.API_ORIGIN ?? "http://localhost:8000";

export type ApiResult<T> = {
  ok: boolean;
  status: number;
  data: T | null;
  error: string | null;
};

/** Server-side fetch to the FastAPI backend, forwarding the Clerk session
 * token. The API resolves the tenant from the token's org claim — the
 * frontend never passes a tenant identifier for client-facing reads. */
export async function apiFetch<T>(path: string, init: RequestInit = {}): Promise<ApiResult<T>> {
  const { getToken } = await auth();
  const token = await getToken();
  let res: Response;
  try {
    res = await fetch(`${API_ORIGIN}${path}`, {
      ...init,
      headers: {
        ...(init.headers ?? {}),
        ...(token ? { Authorization: `Bearer ${token}` } : {}),
      },
      cache: "no-store",
    });
  } catch (e) {
    // API down / DNS / reset: a failed result, never an uncaught page crash.
    return { ok: false, status: 0, data: null, error: `API unreachable (${String(e)})` };
  }
  let data: T | null = null;
  let error: string | null = null;
  const body = await res.text();
  try {
    const parsed = body ? JSON.parse(body) : null;
    if (res.ok) {
      data = parsed as T;
    } else {
      error = describeError(parsed?.detail) ?? (body || `HTTP ${res.status}`);
    }
  } catch {
    error = res.ok ? null : body || `HTTP ${res.status}`;
  }
  return { ok: res.ok, status: res.status, data, error };
}

/** FastAPI error detail → readable text: a string as-is, a 422 validation
 * list as its joined messages. */
function describeError(detail: unknown): string | null {
  if (typeof detail === "string") return detail;
  if (Array.isArray(detail)) {
    const msgs = detail
      .map((d) => (d && typeof d === "object" && "msg" in d ? String(d.msg) : null))
      .filter(Boolean);
    return msgs.length ? msgs.join("; ") : null;
  }
  return null;
}

/** Build the ?start=&end= suffix for time-scoped intel endpoints from the
 * page's ?from=&to= search params (the DateRange picker's URL state). */
export function rangeQuery(from?: string, to?: string): string {
  const p = new URLSearchParams();
  if (from) p.set("start", from);
  if (to) p.set("end", to);
  const qs = p.toString();
  return qs ? `?${qs}` : "";
}

export type Me = {
  email: string;
  display_name: string | null;
  is_superadmin: boolean;
  org_id: string | null;
};

export type TenantSummary = {
  name: string;
  slug: string;
  status: string;
  role: string;
  brand_name: string | null;
  ai_processing_approved: boolean;
  counts: { competitors: number; personas: number; queries: number };
};

export type Tenant = {
  id: number;
  name: string;
  slug: string;
  status: string;
  clerk_org_id: string | null;
  ai_processing_approved: boolean;
  approved_surfaces: string[];
  approved_utility_models: string[];
  monthly_spend_cap_usd: number;
  notify_emails: string[];
  ga4_property_id: string | null;
  /** Audience weights for the pooled headline (family -> 0-100); null = default table. */
  engine_weights?: Record<string, number> | null;
  engine_weights_changed_on?: string | null;
  plan: string;
  fanout_reprobe_enabled: boolean;
  entity_extraction_enabled: boolean;
  aio_geo: { gl?: string; hl?: string } | null;
  created_at: string;
};

export type PlanLimits = {
  label: string;
  max_prompts: number | null;
  max_personas: number | null;
  max_engines: number | null;
  diagnosis: boolean;
  model_tier: string;
  outcome: boolean;
  max_runs_per_day: number | null;
  monthly_price_usd: number;
  shard_probes_per_prompt: number;
  shard_probes_per_run: number;
};

export type OutcomePayload = {
  brand_name: string;
  connected: boolean;
  has_data: boolean;
  series: {
    date: string;
    sessions: number;
    conversions: number;
    brand_score: number | null;
    tracking_gap?: boolean;
  }[];
  engine_totals: { engine: string; sessions: number; conversions: number }[];
  totals: { sessions: number; conversions: number };
  /** Known outages in an engine's link tagging that overlap the chart. */
  tracking_gaps?: { engine: string; start: string; end: string; label: string; note: string }[];
};

export type Run = {
  id: number;
  trigger: string;
  status: "pending" | "running" | "complete" | "failed" | "gated" | "capped";
  surface_set: string[];
  mode_set: string[];
  started_at: string | null;
  finished_at: string | null;
  /** Admin routes only: client payloads never carry cost. */
  cost_usd?: number;
  counts: Record<string, number>;
  error: string | null;
  created_at: string;
};

export type RunResult = {
  id: number;
  query_text: string;
  persona_name: string;
  persona_segment: string;
  surface: string;
  mode: string;
  status: "ok" | "error" | "blocked";
  error: string | null;
  latency_ms: number;
  response_hash: string;
};

export type CostByEngine = {
  source: "live" | "stored answers";
  total_usd: number;
  engines: { surface: string; label: string; answers: number; cost_usd: number; share_pct: number }[];
  /** What the money bought; empty on runs from before it was recorded. */
  by_kind?: { kind: string; label: string; calls: number; cost_usd: number; share_pct: number }[];
  reprobe: {
    cost_usd: number;
    probes: number;
    share_pct: number;
    by_surface: { surface: string; label: string; cost_usd: number }[];
  } | null;
  unattributed_usd: number;
};

export type RunDetail = {
  run: Run;
  results: { result: RunResult; citations: { url: string; domain: string }[] }[];
  /** Admin only: where the run's spend went. */
  cost_by_engine?: CostByEngine;
};

export type AdminRunsPayload = {
  runs: Run[];
  month_spend_usd: number;
  monthly_spend_cap_usd: number;
};

export type RawEnvelope = {
  surface: string;
  mode: string;
  query: string;
  persona: string;
  persona_prompt: string;
  model: string;
  parsed_text: string;
  /** Admin routes only. */
  cost_usd?: number;
  response: unknown;
};

export type AIOSummary = {
  queries_measured: number;
  queries_with_aio: number;
  aio_share_pct: number;
  brand_cited_in_aio: number;
  /** Many questions searched and not one Overview: read as a capture fault,
   * not as 0% (absent on an older API). */
  capture_fault?: boolean;
};

/** Citability fingerprint of a page. Tier-1 = evidence-based citation levers;
 * the rest are machine-legibility hygiene. Fields are optional because pages
 * crawled before the M5 upgrade only carry the hygiene keys. */
export type PageFeatures = {
  quotation_count?: number;
  statistic_count?: number;
  data_point_density?: number;
  has_answer_capsule?: boolean;
  front_loaded?: boolean;
  citation_count?: number;
  promotional_tone_score?: number;
  json_ld: boolean;
  faq_schema: boolean;
  has_tables: boolean;
  recent_year_mentions: number;
  word_count: number;
};

export type OverviewPayload = {
  brand_name: string;
  trend: {
    date: string;
    /** The chart's main line: mention rate that day with its 95% range
     * (null when the day's answers are not on record; absent on an older API). */
    mention_rate?: RateSummary | null;
    competitor_mention_rates?: Record<string, number>;
    /** The composite visibility score: a secondary value. */
    brand_score: number;
    competitors: Record<string, number>;
  }[];
  share_of_voice: Record<string, number>;
  movers: { label: string; kind: string; before: number; after: number; delta: number }[];
  latest: { date: string; brand_score: number; mention_rate?: RateSummary | null } | null;
  aio: AIOSummary;
  /** Provider changes inside the trend window (absent on an older API). */
  series_notes?: { date: string; surface: string; note: string }[];
  /** Pooled mention rate with its 95% range (absent on an older API). */
  mention_rate?: MentionRates["overall"];
  /** What changed that needs action (absent on an older API). */
  alerts?: { severity: "high" | "medium" | "good"; kind: string; text: string }[];
};

export type EngineMode = {
  surface: string;
  label: string;
  mode: "retrieve" | "recall" | "mixed";
  search_rate: number;
  avg_fanout: number | null;
  measured: number;
  from_probe: boolean;
  standing_value: number;
  standing_unit: "cited" | "named";
  standing_label: string;
  named_rate: number;
  cited_rate: number;
  blurb: string;
  play: string;
};

export type EngineModesPayload = {
  brand_name: string;
  engines: EngineMode[];
  modes: {
    recall: { visibility: number; answers: number };
    retrieval: { visibility: number; answers: number };
  };
  composite: { score: number; date: string } | null;
  observed: boolean;
};

export type FanoutShard = {
  id: number | null;
  // Vs this shard's previous re-probe (M25c); null on its first measurement.
  trend: "won_back" | "lost" | "steady" | null;
  text: string;
  engines: string[];
  names_brand: boolean;
  names_competitors: string[];
  // Per-shard presence — only set when source is "reprobed" (M25b).
  brand_present: boolean | null;
  winners: string[];
  source: "reprobed" | "unresolved";
  priority: "high" | "med" | "low" | "";
  probe_status: string;
  probe_engine: string | null;
  probed_at: string | null;
};

export type FanoutScorecardPayload = {
  brand_name: string;
  observed: boolean;
  branded_excluded: boolean;
  prompts: {
    query: string;
    shards_total: number;
    engines_count: number;
    reach_by_engine: Record<string, number>;
    brand_in_answer: boolean;
    contested: number;
    shards_present: number;
    shards_absent: number;
    shards_unresolved: number;
    high_misses: number;
    won_back: number;
    lost: number;
    shards: FanoutShard[];
  }[];
  coverage: { reprobed: number; unresolved: number };
  trend: { won_back: number; lost: number };
  reprobe_enabled: boolean;
};

export type CitationsPayload = {
  domains: { domain: string; category: string; count: number; surfaces: string[] }[];
  power_pages: {
    url: string;
    domain: string;
    category: string;
    citations: number;
    queries: number;
    surfaces: string[];
    on_page: boolean | null;
    competitors_on_page: string[];
    page_features: PageFeatures | null;
  }[];
  consulted_domains: { domain: string; count: number; queries: number }[];
  source_types_by_engine: Record<string, Record<string, number>>;
  aio: AIOSummary;
};

export type Recommendation = {
  id: number;
  gap_ref: string;
  branch: string;
  title: string;
  action_text: string;
  priority: number;
  evidence: "official" | "strong" | "moderate" | "unverified" | "emerging" | "";
  why: string;
  steps: string[] | null;
  query_text: string;
  link: string;
  /** The area of work (lib/recs AREAS); "" for plays added by hand and the focus line. */
  category: string;
  /** How the play ranks. Empty for unranked plays (setup, focus, added by hand). */
  impact: RecImpact | null;
  effort: "hours" | "days" | "weeks" | "";
  control: "own" | "influence" | "earn" | "";
  speed: "days" | "weeks" | "months" | "model" | "";
  targets: RecTarget[] | null;
  status: "open" | "in_progress" | "done" | "dismissed" | "resolved";
  updated_at: string;
};

export type RecImpact = {
  score?: number;
  band?: "high" | "medium" | "low";
  /** False when the score stands on a floor: no measured answer shows the problem yet. */
  measured?: boolean;
  /** One sentence saying what the impact is counted from. */
  basis?: string;
  answers?: number;
  named?: number;
  share_pct?: number;
  questions?: number;
  engines?: string[];
};

/** A concrete thing a play is about: a page, a thread, a sub-question. */
export type RecTarget = {
  kind?: string;
  label: string;
  url?: string;
  detail?: string;
  note?: string;
};

export type PersonasPayload = {
  date: string | null;
  segments: {
    segment: string;
    brand_score: number;
    mention_rate: number;
    citation_rate: number;
    result_count: number;
    competitor_scores: Record<string, number>;
  }[];
  trend: { date: string; segment: string; brand_score: number }[];
};

export type QueryControlsPayload = {
  /** Per-question personas apply only with a generic baseline persona. */
  selective: boolean;
  plan: string;
  personas: { segment: string; name: string; in_plan: boolean }[];
  /** The plan that runs every persona, when some are outside the current one. */
  unlock_plan: string | null;
};

export type QueriesIntelPayload = {
  queries: {
    id: number;
    text: string;
    corpus_tag: string;
    active: boolean;
    /** When and by whom ("client" | "admin") a paused question was paused. */
    paused_at?: string | null;
    paused_by?: string | null;
    /** Persona segments this question runs against, besides the baseline. */
    persona_segments?: string[];
    branded: boolean;
    classification: {
      surface: string;
      web_search_likelihood: string;
      signals: Record<string, number>;
      classifier_version: string;
    } | null;
    latest_results: Record<
      string,
      {
        result_id: number;
        run_id: number;
        status: string;
        mode: string;
        brand_mentioned: boolean;
      }
    >;
  }[];
};

export type EngineScorecard = {
  brand_name: string;
  engines: {
    surface: string;
    queries_measured: number;
    brand_present: number;
    brand_rate: number;
    brand_cited: number;
    citation_rate: number;
    mention_citation_gap: number;
    competitor_present: number;
    top_competitor: string | null;
  }[];
  matrix: {
    id: number;
    query: string;
    corpus_tag: string;
    cells: Record<string, { state: "brand" | "competitor" | "absent"; competitors: string[] }>;
    diagnosis: { type: string; label: string; fix: string };
  }[];
  diagnosis_summary: Record<string, number>;
};

export type RateChange = {
  verdict: "up" | "down" | "no real change" | "not enough data";
  delta: number | null;
  p_value: number | null;
};

export type MentionRate = {
  rate: number;
  low: number;
  high: number;
  answers: number;
  mentioned: number;
  prompts: number;
  change: RateChange;
};

/** The rate from answers a user would actually get: the measured answer.
 * For ChatGPT and Perplexity by API before 2027-01-01, when their measured
 * answer was forced to search, it is their unforced probe instead. */
export type UnforcedRate = {
  rate: number;
  low: number;
  high: number;
  answers: number;
  mentioned: number;
  change: RateChange;
  /** Share of those answers that searched the web; null when unknown. */
  searched_rate?: number | null;
};

export type MentionRates = {
  window: { start: string; end: string; split: string };
  /** Which answers the rates stand for: "generic" (no persona) when the
   * tenant has a generic cell, else "all" segments (legacy persona mode). */
  segment?: "generic" | "all";
  overall: MentionRate & {
    unforced?: UnforcedRate | null;
    /** Forced engines without unforced answers yet (the pooled rate waits). */
    unforced_missing?: string[];
    /** Named when the search is forced (ChatGPT and Perplexity by API, a
     * rotating share of the questions). Null without such answers. */
    when_searching?: Omit<MentionRate, "prompts"> | null;
    /** The pooled rate weights engine families by audience share. */
    weighting?: "audience";
    weights?: { family: string; label: string; weight: number; share_pct: number; pooled: boolean }[];
    /** The one-answer-one-vote pool, for comparison. */
    equal?: MentionRate;
  };
  engines: (MentionRate & {
    surface: string;
    label: string;
    /** Part of this window's rate was measured with the search forced
     * (ChatGPT and Perplexity by API, answers from before 2027-01-01). */
    forced?: boolean;
    unforced?: UnforcedRate | null;
    /** Named when the search is forced; null when the engine has no such answers. */
    when_searching?: Omit<MentionRate, "prompts"> | null;
    /** Google AI Overview only: how often an Overview was shown. The row's
     * rate then reads "named when an Overview was shown". */
    overview?: {
      searches: number;
      shown: number;
      shown_rate: number;
      low: number;
      high: number;
      questions: number;
      questions_shown: number;
      /** Many searches and none showed an Overview: a likely capture fault. */
      capture_fault: boolean;
    } | null;
  })[];
};

/** The headline metrics for one question topic (the query's corpus tag). */
export type TopicRow = MentionRate & {
  topic: string;
  kind: "competitive" | "agent" | "branded";
  questions: number;
  answer_share: number;
  lead_rate: number;
  top_rival: { name: string; share: number } | null;
  sentiment: { positive: number; neutral: number; negative: number };
  rivals_named_rate: number;
  cited_rate: number;
};

export type KpiScorecard = {
  brand_name: string;
  /** Which answers the scorecard stands for (see MentionRates.segment). */
  segment?: "generic" | "all";
  /** Headline: pooled mention rate with 95% ranges (absent on an older API). */
  mention_rates?: MentionRates;
  /** The same metrics split by question topic (absent on an older API). */
  by_topic?: TopicRow[];
  answer_share: number;
  share_breakdown: { name: string; share: number }[];
  prominence: {
    measured: number;
    present: number;
    presence_rate: number;
    lead_rate: number;
    avg_rank: number | null;
    position_distribution: { leads: number; second: number; third_plus: number };
  };
  sentiment: {
    counts: { positive: number; neutral: number; negative: number };
    examples: {
      positive: { query: string; surface: string; snippet: string }[];
      negative: { query: string; surface: string; snippet: string }[];
    };
  };
  head_to_head: { competitor: string; shared: number; wins: number; win_rate: number }[];
  stability: {
    series: { run_id: number; presence_rate: number }[];
    mean: number;
    swing: number;
    stdev: number;
    /** "Steady" | "Moves more than chance" | "Not enough data": from a test
     * of whether the runs differ by more than sampling predicts. */
    label: string;
    /** Run-to-run standard deviation (points) sampling alone predicts. */
    noise_sd?: number | null;
    p_value?: number | null;
    runs_tested?: number;
  };
};

export type ActionPlan = {
  brand_name: string;
  targets: {
    domain: string;
    citations: number;
    queries: number;
    surfaces: string[];
    competitor_assoc: number;
    already_citing_you: boolean;
    example_url: string;
    /** What kind of page it is and the realistic route onto it. */
    kind: string;
    kind_label: string;
    control: "own" | "influence" | "earn";
    route: string;
  }[];
  briefs: {
    query_id: number;
    query: string;
    corpus_tag: string;
    diagnosis: { type: string; label: string; fix: string };
    engines_missing: string[];
    competitors_winning: string[];
    target_sources: { domain: string; rivals: string[] }[];
    subtopics: string[];
    subtopics_source?: "observed" | "heuristic";
    outline: string[];
    /** Set when the query invites a self-ranked list (spam-policy risk). */
    spam_risk?: { level: string; note: string } | null;
    contestability: {
      score: number | null;
      /** Internal key; show `display`. */
      label: string;
      /** "still changing" | "some change" | "settled" | "needs history". */
      display?: string;
      volatility: number | null;
      dependence: number;
      /** Says this is our reasoning, not a measured effect. */
      basis?: string;
    };
    intervention: { id: number; shipped_at: string; url: string } | null;
    citability: {
      ready: boolean;
      /** Enough cited pages were read to say what they share. */
      pattern_ready?: boolean;
      note?: string;
      winners?: string[];
      spec?: {
        quotations: boolean;
        statistic_count: number;
        has_answer_capsule: boolean;
        front_loaded: boolean;
        citation_count: number;
        promotional_tone_score: number;
        json_ld: boolean;
        faq_schema: boolean;
        has_tables: boolean;
        recent_year_mentions: number;
        word_count: number;
      };
      your_page?: { url: string; features: Record<string, unknown> } | null;
      /** Differences on levers a controlled test supports: steps. */
      gaps?: string[];
      /** Differences with no controlled evidence: what we saw, not steps. */
      observations?: string[];
    };
  }[];
  strike_zone: Record<string, number>;
  protect: {
    ready: boolean;
    lost: { url: string; domain: string; queries: string[]; still_cited_on: number }[];
    held: number;
    gained: number;
  };
  summary: Record<string, number>;
};

export type RoutingReport = {
  brand_name: string;
  observed: boolean;
  engines: {
    surface: string;
    measured: number;
    searched: number;
    search_rate: number;
    from_probe: boolean;
  }[];
  prompts: { query: string; engines: Record<string, boolean> }[];
};

export type ContentDraft = {
  id: number;
  source_kind: string;
  source_ref: string;
  title: string;
  body: string;
  model: string;
  status: string;
  updated_at: string;
};

/** A saved draft with what it is for (GET /api/tenant/content/drafts/index). */
export type DraftIndexItem = {
  id: number;
  source_kind: string;
  source_ref: string;
  title: string;
  status: string;
  model: string;
  created_at: string;
  updated_at: string;
  purpose: string;
  /** The fact an accuracy draft corrects; null for other kinds. */
  fact_id: number | null;
  /** The sub-search rows a brief answers (one per run that saw it). */
  shard_ids: number[];
  body?: string;
};

/** A fact on the client's own fact sheet (GET /api/tenant/brand-facts). */
export type ClientBrandFact = {
  id: number;
  category: string;
  label: string;
  subject: string;
  aliases: string[];
  kind: string;
  expected: string;
  active: boolean;
};

type EngineRef = { code: string; label: string };

/** What the account is on (GET /api/tenant/settings). No price, no spend. */
export type AccountSettings = {
  account: string;
  plan: {
    name: string;
    limits: {
      questions: number | null;
      personas: number | null;
      engines: number | null;
      markets: number | null;
      scheduled_runs_per_day: number | null;
      answers_per_question: number;
    };
    includes: { diagnosis: boolean; visits_from_ai: boolean; sub_search_checks: boolean };
  };
  usage: { questions_active: number; personas: number; competitors: number };
  engines: { measured: EngineRef[]; not_measured: EngineRef[]; imported: EngineRef[] };
  schedule: { set: boolean; enabled: boolean; in_words: string; next_run_at: string | null };
  emails: string[];
  ga4: { connected: boolean };
  ai_processing_approved: boolean;
};

export type AccuracyReport = {
  brand_name: string;
  facts_on_file: number;
  measured: number;
  error_count: number;
  errors: {
    fact_id: number;
    subject: string;
    category: string;
    severity: string;
    expected: string;
    stated: string;
    detail: string;
    snippet: string;
    engines: string[];
  }[];
};

export type BrandReport = {
  brand_name: string;
  queries_tracked: number;
  measured: number;
  presence_rate: number;
  sentiment: Record<string, number>;
  accuracy_issues: number;
  observed: boolean;
  queries: {
    query: string;
    surfaces: {
      surface: string;
      present: boolean;
      sentiment: string | null;
      snippet: string;
    }[];
    accuracy: {
      subject: string;
      stated: string;
      expected: string;
      detail: string;
      engine: string;
    }[];
  }[];
};

export type WhitespaceReport = {
  brand_name: string;
  measured: number;
  entity_count: number;
  observed: boolean;
  entities: {
    name: string;
    count: number;
    segments: string[];
    engines: string[];
  }[];
};

export type FanoutReport = {
  brand_name: string;
  observed: boolean;
  prompts: {
    query: string;
    count: number;
    subqueries: { text: string; engines: string[] }[];
  }[];
};

export type AccessAuditAgent = {
  agent: string;
  role: string;
  kind: string;
  /** True only when robots.txt allows every checked path. */
  allowed: boolean;
  /** The checked paths (homepage and cited pages) robots.txt disallows. */
  disallowed_paths?: string[];
  paths_checked?: number;
  mentioned: boolean;
};

export type AccessRendering = {
  verdict: "pass" | "warn" | "fail";
  word_count: number;
  reason: string;
  signals: { mount_node?: boolean; noscript_warning?: boolean; script_heavy?: boolean };
};

export type AccessAuditDomain = {
  domain: string;
  error: string | null;
  robots_status: number | null;
  agents: AccessAuditAgent[];
  has_llms_txt: boolean;
  has_json_ld: boolean;
  status_normal: number | null;
  /** GPTBot's status (training crawler); the per-bot probes are in ua_probes. */
  status_bot: number | null;
  /** Always false: a probe from our address cannot show a real crawler is blocked. */
  ua_blocked: boolean;
  /** Our test request under a bot's user agent was refused. Inconclusive. */
  ua_inconclusive?: boolean;
  ua_probes?: { agent: string; kind: string; status: number | null; blocked: boolean; refused?: boolean }[];
  rendering: AccessRendering;
  entity: {
    has_sameas: boolean;
    has_org_schema: boolean;
    links_wikipedia: boolean;
    links_wikidata: boolean;
  };
  grade: "pass" | "warn" | "fail";
  issues: string[];
};

export type EngineReadiness = {
  code: string;
  label: string;
  mode: "API" | "Browser" | "SERP";
  available: boolean;
  on: boolean;
  needs: string[];
  verdict:
    | "ready" | "unavailable" | "import_only" | "imported" | "off" | "outside_plan" | "not_run_yet"
    | "missing_key" | "blocked" | "error" | "withheld"
    | "check_ok" | "check_failed" | "check_parse";
  hint: string;
  last_run: { run_id: number | null; at: string | null; ok: number; blocked: number; error: number };
  /** Latest live engine check (absent on an older API). */
  check?: {
    status: string;
    at: string;
    latency_ms: number;
    model: string;
    citations: number;
    detail: string;
  } | null;
};

export type ReadinessPayload = {
  engines: EngineReadiness[];
  checks: { label: string; ok: boolean; hint: string }[];
  /** Database, Redis, workers, scheduler (absent on an older API). */
  system?: { label: string; ok: boolean; hint: string }[];
};

export type TenantDetail = {
  tenant: Tenant;
  brand_profile: { brand_name: string; aliases: string[]; domains: string[] } | null;
  competitors: { id: number; name: string; aliases: string[]; domains: string[] }[];
  personas: { id: number; name: string; prompt_text: string; segment_tag: string }[];
  queries: { id: number; text: string; corpus_tag: string; active: boolean; branded: boolean }[];
  surfaces: { id: number; code: string; enabled: boolean }[];
  plans: Record<string, PlanLimits>;
};

export type AgentPage = {
  path: string;
  hits: number;
  user: number;
  search: number;
  training: number;
  agent: number;
  errors: number;
  cited: number;
  /** Verified fetches by ChatGPT-User, Claude-User or Perplexity-User that got the page. */
  answer_reads: number;
  /** The assistants those fetches were for. */
  answer_by: string[];
};

export type AgentAnalytics =
  | { has_data: false; days: number }
  | {
      has_data: true;
      days: number;
      total_hits: number;
      verified_share: number;
      error_rate: number;
      by_purpose: Record<"search" | "user" | "agent" | "training", number>;
      by_company: { company: string; hits: number }[];
      by_bot: {
        bot: string;
        company: string;
        purpose: string;
        hits: number;
        verified: number;
        errors: number;
      }[];
      series: { date: string; search: number; user: number; agent: number; training: number }[];
      top_pages: AgentPage[];
      user_fetch_pages: AgentPage[];
      read_not_cited: AgentPage[];
      cited_at_risk: { path: string; cited: number; reason: string }[];
      broken_pages: AgentPage[];
      pages_tracked: number;
    };

export type RateSummary = { rate: number; low: number; high: number; answers: number; mentioned: number };

export type AnswerShape =
  | { has_data: false; days: number }
  | {
      has_data: true;
      days: number;
      engines: {
        surface: string;
        label: string;
        model: string;
        answers: number;
        logged_in: boolean | null;
        first_seen: string;
        last_seen: string;
        search_rate: number;
        search_rate_source: string;
        citations_per_answer: number;
        inline_share: number;
        own_share: number;
        third_party_share: number;
        rival_share: number;
        mention: RateSummary;
        mentioned_unlinked_share: number;
        model_note: string;
      }[];
      model_changes: { surface: string; label: string; model: string; since: string }[];
      current_models: Record<string, string>;
      memory_vs_search: {
        surface: string;
        label: string;
        memory: RateSummary | null;
        search: RateSummary | null;
        verdict: string;
      }[];
      perception: {
        sentences: number;
        themes: {
          theme: string;
          mentions: number;
          objections: number;
          memory: number;
          search: number;
          examples: string[];
        }[];
      };
    };

/** One sub-search an engine ran, and what a re-run of it found. */
export type ReplaySub = {
  text: string;
  /** Set when the sub-search was limited to one website (`site:`). */
  site: string | null;
  site_kind: "you" | "rival" | "other" | null;
  site_name: string | null;
  looked_for: string | null;
  status: "you" | "rivals" | "nobody" | "unchecked";
  winners: string[];
};

/** One engine's latest answer to a question, replayed for the simulator. */
export type ReplayEngine = {
  surface: string;
  label: string;
  date: string;
  subs: ReplaySub[];
  named: boolean;
  rank: number | null;
  snippet: string | null;
  rivals_named: string[];
  sources: { domain: string; url: string; kind: "you" | "rival" | "other" }[];
  sources_total: number;
};

export type FanoutReplay = {
  brand_name: string;
  prompts: { query: string; engines: ReplayEngine[] }[];
};

/** Which websites the engines searched inside (`site:`) while answering. */
export type SiteSearches = {
  days: number;
  brand: string;
  has_domains: boolean;
  sub_searches: number;
  site_searches: number;
  owned: number;
  rivals: number;
  other: number;
  owned_share: number;
  targets: {
    name: string;
    kind: "owned" | "competitor" | "other";
    domains: string[];
    count: number;
    engines: Record<string, number>;
    top_asks: string[];
  }[];
  owned_engines: Record<string, number>;
  looked_for: { text: string; count: number; engines: string[] }[];
};

export type OwnPages = {
  days: number;
  domains: string[];
  has_logs: boolean;
  has_first_party: boolean;
  /** Any own page has a Brave index check. */
  has_brave?: boolean;
  pages_total: number;
  flagged: number;
  pages: {
    path: string;
    url: string | null;
    cited: number;
    inline: number;
    engines: string[];
    crawl: {
      status: string;
      http_status: number | null;
      checked: string | null;
      has_updated_date: boolean;
      latest_year: number;
      has_price: boolean;
      noindex?: boolean;
      /** True/false when Brave was asked; null or absent when it wasn't. */
      brave_indexed?: boolean | null;
    } | null;
    fact_conflicts: {
      subject: string;
      expected: string;
      stated: string;
      snippet: string;
      kind?: string;
      label?: string;
    }[];
    bot_reads: number;
    bot_errors: number;
    first_party: Record<string, number>;
    flags: string[];
  }[];
  in_ai_features_not_sampled: { path: string; first_party: Record<string, number> }[];
};

export type FirstPartySummary = {
  available: Record<string, string>;
  sources: { source: string; label: string; metric: string; total: number; from: string | null; to: string | null; rows: number }[];
};

export type SamplePlan = {
  runs_per_week: number;
  target_change_pts: number;
  window_days: number;
  summary: string;
  engines: {
    surface: string;
    label: string;
    baseline_rate: number;
    answers_per_run: number;
    answers_per_half_window: number;
    needed_per_half_window: number;
    detectable_change_pts: number | null;
    can_detect_target: boolean;
    ready_by: string | null;
    more_answers_needed_x: number | null;
    too_few_to_plan?: boolean;
  }[];
};

export type Briefing = {
  brand: string;
  winning: {
    verdict: "gaining" | "losing" | "holding" | "baseline" | "unknown";
    line: string;
    rate: number | null;
    low: number | null;
    high: number | null;
    answers: number;
    top_rival: { name: string; share: number } | null;
  };
  why: { kind: string; tone: string; text: string }[];
  /** How many recommendations are open on the ranked list. */
  open?: number;
  this_week: {
    id: number;
    /** The job's place on the ranked list (the picks are varied, so not 1-2-3). */
    rank?: number;
    title: string;
    kind: string;
    category: string;
    area: string;
    impact: "high" | "medium" | "low" | "";
    evidence: string;
    why: string;
    link: string;
    status: string;
  }[];
  focus: string | null;
};

/** A rate with its counts and no range (the agent-prompt panel). */
export type PickCount = { rate: number; answers: number; mentioned: number };

export type PickSummary = {
  /** The brand is the first tracked brand the answer names. */
  named_first: PickCount;
  named: PickCount;
  /** Percent of answers that name no tracked brand. */
  none_named: number;
  top_rival: { name: string; rate: number } | null;
  leader: string | null;
};

export type AgentPicks = {
  has_prompts: boolean;
  has_data: boolean;
  brand: string;
  days?: number;
  overall?: PickSummary;
  kinds: ({ kind: string } & PickSummary)[];
  engines: ({ surface: string; label: string } & PickSummary)[];
  prompts: ({ text: string; kind: string } & PickSummary)[];
};

export type ProofSignal = {
  key: string;
  label: string;
  kind: "rate" | "count" | "context";
  before: number | null;
  after: number | null;
  before_n?: number;
  after_n?: number;
  delta_pts?: number | null;
  control_delta_pts?: number | null;
  net_pts?: number | null;
  /** The 95% range and p-value of net_pts; null when there is no control. */
  net_low_pts?: number | null;
  net_high_pts?: number | null;
  net_p_value?: number | null;
  change_pct?: number | null;
  control_change_pct?: number | null;
  verdict: string;
  note: string;
  /** True for "stated wrong": a fall is the good direction. */
  lower_is_better?: boolean;
};

/** One fix, measured: an experiment with what it was, what it predicted and what happened. */
export type ProofItem = {
  id: number;
  query: string;
  description: string;
  url: string;
  path: string;
  shipped_at: string;
  window_days: number;
  /** proven, improved, no_change, worse and not_enough_data are verdicts,
   * given once when the after-window is full. awaiting, measuring and early
   * are looks before that. confounded can be either. */
  status:
    | "proven"
    | "improved"
    | "no_change"
    | "worse"
    | "not_enough_data"
    | "early"
    | "measuring"
    | "awaiting"
    | "confounded";
  headline: string;
  /** True once the after-window is full: the status is the verdict. */
  final: boolean;
  /** The date the verdict is read (ISO). */
  verdict_on: string;
  /** Why a rise is "improved" and not "proven". */
  capped_by: "" | "no_control" | "overlap" | "multiple_comparisons";
  has_control: boolean;
  /** Other fixes measured on the same answers in the same weeks. */
  overlaps: { id: number; description: string; shipped_at: string }[];
  signals: ProofSignal[];
  /** Engine changes inside this window; their answers were left out. */
  breaks?: { date: string; surface: string; label: string; note: string }[];
  /** logged: a person recorded it. detected: the crawl saw the page change. */
  source: "logged" | "detected";
  /** "" for the brand; a rival's name for a change on a rival's page. */
  subject: string;
  metric: "mentions" | "wrong_fact" | "page_cited";
  play: string;
  category: string;
  control: string;
  evidence: string;
  recommendation_id: number | null;
  /** The recommendation's impact record when the fix shipped. */
  predicted: { band: "high" | "medium" | "low" | ""; score: number | null; basis: string } | null;
  questions: string[];
  families: string[];
  by_engine: {
    family: string;
    label: string;
    before: number | null;
    after: number | null;
    before_n: number;
    after_n: number;
    delta_pts: number | null;
    verdict: string;
  }[];
  /** What the crawl saw change on the fix's page. */
  changes: { kind: string; summary: string; url: string; detected_at: string }[];
};

/** A change the crawl saw on a cited page between two visits. */
export type PageChangeRow = {
  id: number;
  url: string;
  owner: "brand" | "competitor" | "other";
  owner_label: string;
  kinds: string[];
  /** Everything that changed on the page between the two crawls. */
  summaries: string[];
  material: boolean;
  /** [last seen unchanged, first seen changed], ISO dates. */
  between: [string, string];
  intervention_id: number | null;
};

export type Proof = {
  window_days: number;
  summary: string | null;
  items: ProofItem[];
  /** Changes on rivals' pages, measured on that rival's mentions. */
  rival_items?: ProofItem[];
  changes?: PageChangeRow[];
};

export type AdsReport = {
  brand: string;
  days: number;
  has_data: boolean;
  answers: number;
  units: number;
  brand_share: number;
  engines: { surface: string; label: string; answers: number; with_ads: number; ad_rate: number }[];
  advertisers: { name: string; type: string; units: number; share: number; example: string }[];
};

export type WaitlistSignup = {
  id: number;
  name: string;
  email: string;
  title: string;
  company: string;
  industry: string;
  status: string;
  source: string;
  utm: Record<string, string> | null;
  note: string;
  submissions: number;
  created_at: string;
  updated_at: string;
};

export type WaitlistReport = {
  signups: WaitlistSignup[];
  counts: Record<string, number>;
  statuses: string[];
};

// ---- Stream S6: recommendations that learn from measured outcomes ----------

/** On a card's impact record when measured outcomes for this kind of fix
 * moved its projected impact: by what factor, and on how many outcomes. */
export type RecLearned = {
  kind: string;
  trials: number;
  successes: number;
  factor: number;
};

/** The track record of one kind of fix: counts only. `line` is the sentence
 * a card shows. */
export type KindTrackRecord = {
  trials: number;
  successes: number;
  own_trials: number;
  own_successes: number;
  line: string;
};

/** Only kinds with enough measured outcomes are present. */
export type TrackRecordPayload = {
  min_trials: number;
  kinds: Record<string, KindTrackRecord>;
  note: string;
};

export type CalibrationRow = {
  kind: string;
  /** The table's odds recorded on the measured fixes; null with no trials. */
  prior: number | null;
  trials: number;
  successes: number;
  tenants: number;
  posterior: number | null;
  applied: boolean;
  capped: boolean;
  factor: number | null;
  status: string;
  own_trials: number;
  own_successes: number;
  left_out: Record<string, number>;
  left_out_total: number;
};

export type CalibrationPayload = {
  kinds: CalibrationRow[];
  reasons: Record<string, string>;
  prior_strength: number;
  min_trials: number;
  max_step: number;
  since: string;
};

// --- Upgrade S2 (analysis): GET /api/tenant/analysis ------------------------

/** One half of the window: the rate (null without answers) and its counts. */
export type AnalysisHalf = { rate: number | null; mentioned: number; answers: number };

export type AnalysisBreak = { date: string; surface: string; label: string; note: string };

export type AnalysisFamily = {
  family: string;
  label: string;
  /** Share of the pool the within-question change is taken over. */
  share_pct: number | null;
  first: AnalysisHalf;
  second: AnalysisHalf;
  /** The family's own move with the question mix held fixed, in points. */
  within_change: number | null;
  /** Points of the pooled change from this family, mix held fixed. */
  within: number | null;
  /** Points that come only from which questions were answered in each half. */
  mix: number | null;
  total: number | null;
  change: RateChange;
};

export type AnalysisMover = {
  query: string;
  /** Points of the pooled change that come from this question. */
  contribution: number | null;
  first: AnalysisHalf;
  second: AnalysisHalf;
  change: RateChange;
};

export type AnalysisMovement = {
  ready: boolean;
  reason: string | null;
  first: AnalysisHalf;
  second: AnalysisHalf;
  breaks: AnalysisBreak[];
  spans_break: boolean;
  /** Present when ready. change = within + mix, in points. */
  change?: number;
  within?: number;
  mix?: number;
  verdict?: RateChange;
  families?: AnalysisFamily[];
  movers?: { up: AnalysisMover[]; down: AnalysisMover[] };
  questions_compared?: number;
  questions_one_half_only?: number;
};

export type AnalysisRange = { low: number | null; high: number | null; meaning: string };

export type AnalysisGeneralisation = {
  ready: boolean;
  reason: string | null;
  rate: number;
  answers: number;
  questions: number;
  min_questions: number;
  draws: number;
  answer_range: AnalysisRange;
  /** Null when there are too few questions; `question_range_reason` says so. */
  question_range: AnalysisRange | null;
  question_range_reason: string | null;
  effective_answers: number | null;
  design_effect: number | null;
};

export type AnalysisPair = {
  label: string;
  api_surface: string;
  web_surface: string;
  questions: number;
  both_named: number;
  api_only: number;
  web_only: number;
  neither: number;
  agreement: { rate: number | null; low: number | null; high: number | null } | null;
  kappa: number | null;
  kappa_min_questions: number;
  citation_overlap: { mean_jaccard: number | null; questions: number } | null;
  api_answers: number;
  web_answers: number;
  api_questions: number;
  web_questions: number;
  forced_excluded: number;
};

export type AnalysisVersus = {
  answers: number;
  rival_only: number | null;
  brand_only: number | null;
};

export type AnalysisRival = {
  name: string;
  rate: number;
  low: number;
  high: number;
  first: AnalysisHalf;
  second: AnalysisHalf;
  delta: number | null;
  change: RateChange;
  head_to_head: { first: AnalysisVersus; second: AnalysisVersus };
};

export type Analysis = {
  window: { start: string; end: string; split: string };
  segment: string;
  headline: {
    rate: number;
    low: number;
    high: number;
    answers: number;
    mentioned: number;
    prompts: number;
    change: RateChange;
  };
  movement: AnalysisMovement;
  generalisation: AnalysisGeneralisation;
  api_vs_app: { ready: boolean; reason: string | null; pairs: AnalysisPair[]; limit: string };
  rivals: { ready: boolean; reason: string | null; rivals: AnalysisRival[] };
};

// --- Upgrade S4 (discovery): what to track next -----------------------------

/** One suggestion or request: a question to add, a rival to add, or a
 * question to pause. `evidence.summary` is the sentence shown beside it. */
export type TrackingSuggestion = {
  id: number;
  kind: "question" | "rival" | "pause";
  text: string;
  status: "suggested" | "requested" | "approved" | "dismissed";
  score: number;
  evidence: {
    summary?: string;
    /** The question names the brand, so it is filed as a branded question. */
    will_be_branded?: boolean;
    /** The search string engines ran, when the client reworded it. */
    searched_as?: string;
    names_rivals?: string[];
    questions?: string[];
    engines?: string[];
    trend?: "higher" | "lower" | "same" | "not_enough_data";
    domain?: string;
    reason?: "always_named" | "nothing_moved";
    operator_note?: string;
    [key: string]: unknown;
  };
  /** Typed by the client, not suggested from the data. */
  from_client: boolean;
  /** Turned down by the operator (as opposed to dismissed by the client). */
  declined: boolean;
  requested_by: string | null;
  created_at: string | null;
  decided_at: string | null;
  decided_by?: string | null;
};

export type PlanRoom = { plan: string; active: number; max: number | null; full: boolean };

export type DiscoveryPayload = {
  window_days: number;
  thresholds: {
    subsearch_answers: number;
    subsearch_words: number;
    rival_answers: number;
    rival_engines: number;
    stale_answers: number;
    stale_runs: number;
  };
  scan: {
    questions: { sub_searches: number; repeated: number; left_out: Record<string, number> };
    rivals: { answers_read: number };
  };
  plan: PlanRoom;
  questions: TrackingSuggestion[];
  rivals: TrackingSuggestion[];
  pauses: TrackingSuggestion[];
  /** Requests waiting for the operator first, then what was decided. */
  requests: TrackingSuggestion[];
};

export type TrackingRequestsPayload = {
  plan: PlanRoom;
  open: TrackingSuggestion[];
  decided: TrackingSuggestion[];
};

// ---- Upgrade S5: pre-flight test for content --------------------------------

/** One arm's counts on one engine (or all engines). `trials` is the number
 * that returned an answer; failed and skipped calls are counted apart. */
export type PreflightArmCounts = {
  trials: number;
  failed: number;
  skipped: number;
  cited: number;
  cited_first: number;
  mean_rank: number | null;
  named: number;
  no_citations: number;
};

export type PreflightSummary = {
  arms: ("draft" | "current")[];
  engines: { engine: string; label: string; arms: Record<string, PreflightArmCounts> }[];
  overall: Record<string, PreflightArmCounts>;
  comparison: {
    draft_cited: number;
    draft_trials: number;
    current_cited: number;
    current_trials: number;
    difference_pts: number | null;
    p_value: number | null;
    verdict: "draft_cited_more" | "current_cited_more" | "no_clear_difference";
    statement: string;
  } | null;
  /** The rival pages, most cited first, counted over the draft's trials. */
  rivals: { key: string; url: string; label: string; trials: number; cited: number; cited_first: number }[];
  trials_per_arm: number;
  candidate_chars_tested: number;
  candidate_truncated: boolean;
  notes: string[];
  caveat: string;
};

/** A pre-flight test (GET /api/tenant/preflight, and /{id} for the detail). */
export type PreflightTest = {
  id: number;
  draft_id: number | null;
  question: string;
  current_url: string;
  status: "queued" | "running" | "done" | "failed";
  error: string;
  created_at: string;
  finished_at: string | null;
  candidate_chars: number;
  rivals: {
    url: string;
    domain: string;
    label: string;
    /** null = not fetched (not needed, or the test has not run yet). */
    loaded: boolean | null;
    chars: number;
    cited_answers: number;
  }[];
  /** Empty object until the test is done. */
  summary: PreflightSummary | Record<string, never>;
  caveat: string;
};

export type PreflightOverview = {
  available: boolean;
  reason: string;
  engines: string[];
  questions: { id: number; text: string }[];
  own_domains: string[];
  trials_per_arm: number;
  max_chars: number;
  doc_chars: number;
  per_hour: number;
  per_day: number;
  caveat: string;
  tests: PreflightTest[];
};

// --- Upgrade S1 (answer reader) ------------------------------------------------
export type ReaderShare = {
  rate: number;
  low: number;
  high: number;
  answers: number;
  mentioned: number;
};

export type ReaderTally = {
  recommended: ReaderShare;
  named_not_recommended: ReaderShare;
  warned: ReaderShare;
  named_at_all: ReaderShare;
  median_position: number | null;
  positioned_answers: number;
};

export type ReaderSummary = {
  observed: boolean;
  brand_name: string;
  segment: string;
  window: { start: string; end: string };
  min_answers: number;
  reader_on: boolean;
  coverage: { answers: number; read: number; rate: number };
  method: string;
  brand?: ReaderTally;
  competitors?: (ReaderTally & { name: string })[];
};

export type ReaderAgreement = {
  reader_version: string;
  window: { start: string; end: string };
  answers_read: number;
  agree: number;
  agreement_rate: number | null;
  low: number | null;
  high: number | null;
  both_named: number;
  neither_named: number;
  reader_only: number;
  detector_only: number;
  disagreements: {
    result_id: number;
    run_id: number;
    query_text: string;
    surface: string;
    created_at: string;
    reader_named: boolean;
    detector_named: boolean;
  }[];
  validated: boolean;
  note: string;
};

// --- Upgrade S3: programmatic access (Settings → Access) ---
export type AccessToken = {
  id: number;
  name: string;
  /** The first characters of the token, to tell tokens apart. */
  prefix: string;
  created_at: string;
  created_by: string;
  last_used_at: string | null;
  revoked_at: string | null;
};

/** The create call's answer: the only time the token itself is returned. */
export type NewAccessToken = AccessToken & { token: string };

export type AccessWebhook = {
  id: number;
  kind: "slack" | "json";
  /** Masked: the host and the last characters only. */
  url: string;
  events: string[];
  active: boolean;
  created_at: string;
  last_status: string;
  last_delivered_at: string | null;
  /** Present once, on creation of a "json" webhook. */
  secret?: string;
};

export type AccessSettings = {
  tokens: AccessToken[];
  webhooks: AccessWebhook[];
  endpoints: { rest: string; mcp: string; absolute: boolean };
  limits: { tokens: number; webhooks: number; requests_per_minute: number };
};
