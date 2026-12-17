// The words the product uses for a recommendation's area, rank and effort,
// and the one ranked list every screen reads from. Kept in one place so the
// Recommendations page, the overview and every screen's priority action say
// the same thing. Mirrors api/impact.py and api/recommendations_service.py.

import type { Recommendation } from "./api";

export const AREAS: { key: string; label: string; asks: string }[] = [
  { key: "structure", label: "Website structure", asks: "Can AI reach and read your site?" },
  { key: "content", label: "Website content", asks: "Do your pages answer what buyers ask?" },
  { key: "accuracy", label: "Facts and accuracy", asks: "Is what AI says about you right?" },
  { key: "positioning", label: "How AI describes you", asks: "When AI names you, what caveat does it add?" },
  { key: "third_party", label: "Third-party mentions", asks: "Are you on the pages AI cites?" },
  { key: "reviews", label: "Reviews and ratings", asks: "What do review sites say about you?" },
  { key: "community", label: "Community and video", asks: "Are you in the conversations AI quotes?" },
  { key: "platforms", label: "Listings and platforms", asks: "Do stores and platforms list you correctly?" },
];

export const AREA_LABEL: Record<string, string> = {
  ...Object.fromEntries(AREAS.map((a) => [a.key, a.label])),
  setup: "Measurement",
};

/** Areas where someone else's page is the work: each play says what is realistic. */
export const OFF_SITE_AREAS = new Set(["third_party", "reviews", "community"]);

export const BAND_LABEL: Record<string, string> = {
  high: "High impact",
  medium: "Medium impact",
  low: "Low impact",
};
export const BAND_BARS: Record<string, number> = { high: 3, medium: 2, low: 1 };

export const CONTROL_LABEL: Record<string, string> = {
  own: "In your control",
  influence: "You can influence it",
  earn: "Has to be earned",
};
export const CONTROL_HELP: Record<string, string> = {
  own: "Your own site, profiles or facts: you decide.",
  influence: "Someone else's page, with a normal way in: a profile to claim, a thread to answer, a correction to request.",
  earn: "Someone else decides whether you appear at all.",
};

export const EFFORT_LABEL: Record<string, string> = {
  hours: "A few hours",
  days: "A few days",
  weeks: "Weeks",
};

export const SPEED_LABEL: Record<string, string> = {
  days: "Days, once recrawled",
  weeks: "Weeks",
  months: "Months",
  model: "The next model version",
};

export const EVIDENCE: Record<string, { label: string; help: string }> = {
  official: { label: "Official", help: "the platform's own documentation, read at the original" },
  strong: {
    label: "Strong",
    help: "a peer-reviewed controlled experiment tests this directly, and a second source agrees",
  },
  moderate: {
    label: "Moderate",
    help: "one controlled experiment, a mechanism a literature review supports, or the cause is measured in your own data",
  },
  unverified: {
    label: "Platform docs, not yet re-read",
    help: "the platform's documentation describes this; we have not yet re-read that page at the original",
  },
  emerging: { label: "Emerging", help: "an observed pattern or our reasoning: not tested" },
};

export const isActive = (r: Recommendation) => r.status === "open" || r.status === "in_progress";
const scoreOf = (r: Recommendation) => r.impact?.score ?? 0;

/** The ranked list as every screen shows it: open tasks, highest projected
 * impact first. The focus line and measurement notices aren't tasks. Same
 * order as api ranked_open. */
export function rankedList(recs: Recommendation[]): Recommendation[] {
  return recs
    .filter((r) => isActive(r) && r.branch !== "strategy" && r.category !== "setup")
    .sort(
      (a, b) =>
        b.priority - a.priority ||
        scoreOf(b) - scoreOf(a) ||
        (a.gap_ref < b.gap_ref ? -1 : a.gap_ref > b.gap_ref ? 1 : 0),
    );
}

/** The top of the list, varied: the biggest job in each area that carries
 * real impact (high or medium), then the next biggest overall with at most
 * two from one area, then whatever is left. Always in rank order. Mirrors
 * api start_here. */
export function startHere(ranked: Recommendation[], n = 5): Recommendation[] {
  const area = (r: Recommendation) => r.category || r.branch;
  const picked = new Set<Recommendation>();
  const perArea = new Map<string, number>();
  const take = (r: Recommendation) => {
    picked.add(r);
    perArea.set(area(r), (perArea.get(area(r)) ?? 0) + 1);
  };
  for (const r of ranked) {
    if (picked.size >= n) break;
    const band = r.impact?.band;
    if (!perArea.get(area(r)) && (band === "high" || band === "medium" || r.branch === "manual")) take(r);
  }
  for (const cap of [2, n]) {
    for (const r of ranked) {
      if (picked.size >= n) break;
      if (!picked.has(r) && (perArea.get(area(r)) ?? 0) < cap) take(r);
    }
  }
  return ranked.filter((r) => picked.has(r));
}

/** Which kinds of recommendation each screen holds the evidence for. A
 * recommendation also belongs to the screen its own "See the data" link
 * points at. A screen missing here has no ranked work of its own. */
const SCREEN_BRANCHES: Record<string, string[]> = {
  engines: ["crawler_access", "meta"],
  queries: ["web_search", "aio", "training", "subquery"],
  citations: ["reviews", "earned", "press", "community", "video", "reference", "listing", "evidence"],
  pages: ["own_page", "refresh", "broken_page", "read_not_cited", "owned"],
  "action-plan": ["web_search", "aio", "refresh", "reviews", "earned", "press", "community", "video", "reference", "listing"],
  brand: ["accuracy", "objection"],
  agents: ["crawler_access", "broken_page", "read_not_cited"],
  fanout: ["subquery", "web_search", "aio"],
  answers: ["objection", "training"],
};

export type RankedRec = { rec: Recommendation; rank: number };

/** The ranked recommendations whose evidence is on this screen, with their
 * place in the whole list. "scorecard" is the whole list. */
export function forScreen(ranked: Recommendation[], screen: string): RankedRec[] {
  const all = ranked.map((rec, i) => ({ rec, rank: i + 1 }));
  if (screen === "scorecard") return all;
  const branches = new Set(SCREEN_BRANCHES[screen] ?? []);
  const path = `/dashboard/${screen}`;
  return all.filter(({ rec }) => branches.has(rec.branch) || (rec.link ?? "").split("#")[0] === path);
}

export const recHref = (id: number) => `/dashboard/recommendations?rec=${id}#rec-${id}`;

/** What a group of same-kind recommendations is called when the list folds
 * the fourth and later ones away. */
export const KIND_PLURAL: Record<string, string> = {
  web_search: "questions that need a page",
  aio: "questions that need a page",
  subquery: "questions with uncovered sub-searches",
  refresh: "pages that lost a citation",
  own_page: "pages of yours with a problem",
  broken_page: "pages that error for AI bots",
  crawler_access: "AI bots that can't get in",
  accuracy: "wrong facts",
  reviews: "review sites",
  earned: "lists",
  press: "outlets",
  community: "communities",
  video: "video sources",
  listing: "listings",
  objection: "caveats",
};
