import Link from "next/link";
import {
  apiFetch,
  rangeQuery,
  type Me,
  type QueriesIntelPayload,
  type QueryControlsPayload,
} from "@/lib/api";
import { ActiveToggle, PersonaPicker } from "./query-controls";
import { DashNav } from "@/components/dash-nav";
import { NoOrgNotice } from "@/components/no-org-notice";
import { ScreenLead } from "@/components/screen-lead";
import { LIKELIHOOD_COLORS, LIKELIHOOD_LABELS, surfaceLabel, humanize } from "@/lib/viz";
import { EngineMark } from "@/components/ui";
import { AddToPlan } from "@/components/plan-buttons";

const short = (t: string, n = 44) => (t.length > n ? t.slice(0, n - 1) + "…" : t);

function ClassificationChip({
  classification,
}: {
  classification: { web_search_likelihood: string; signals: Record<string, number> } | null;
}) {
  if (!classification) {
    return <span className="text-xs text-[var(--text-3)]">not classified yet</span>;
  }
  const bucket = classification.web_search_likelihood;
  return (
    <span
      className="inline-flex items-center gap-1.5 text-xs text-[var(--text)]"
      title={`signals: ${JSON.stringify(classification.signals)}`}
    >
      <span
        className="inline-block h-2.5 w-2.5 rounded-full"
        style={{ background: LIKELIHOOD_COLORS[bucket] ?? "var(--border-strong)" }}
      />
      {LIKELIHOOD_LABELS[bucket] ?? bucket}
    </span>
  );
}

function ModeLinks({
  entries,
}: {
  entries: [string, { result_id: number; run_id: number; status: string }][];
}) {
  if (entries.length === 0) {
    return <span className="text-xs text-[var(--text-3)]">no results yet</span>;
  }
  return (
    <div className="flex flex-col gap-1">
      {entries.map(([surface, result]) =>
        result.status === "ok" ? (
          <Link
            key={surface}
            href={`/dashboard/runs/${result.run_id}/results/${result.result_id}`}
            className="inline-flex items-center gap-1.5 text-xs text-[var(--accent-2)] hover:underline"
          >
            <EngineMark surface={surface} size={14} />
            {surfaceLabel(surface)}
          </Link>
        ) : (
          // A failed capture is missing data, not bad news about the brand:
          // quiet text, not the bad-news pill.
          <span key={surface} className="inline-flex items-center gap-1.5 text-xs text-[var(--text-3)]">
            <EngineMark surface={surface} size={14} />
            {surfaceLabel(surface)}: no answer
          </span>
        ),
      )}
    </div>
  );
}

export default async function QueriesPage({
  searchParams,
}: {
  searchParams: Promise<{ from?: string; to?: string }>;
}) {
  const { from, to } = await searchParams;
  const [me, intel, controls] = await Promise.all([
    apiFetch<Me>("/api/me"),
    apiFetch<QueriesIntelPayload>(`/api/tenant/queries-intel${rangeQuery(from, to)}`),
    apiFetch<QueryControlsPayload>("/api/tenant/query-controls"),
  ]);
  if (intel.status === 403) {
    return (
      <NoOrgNotice active="Queries" isSuperadmin={me.data?.is_superadmin} detail={intel.error} />
    );
  }
  const queries = intel.data?.queries ?? [];
  const activeQueries = queries.filter((q) => q.active);
  const pausedQueries = queries.filter((q) => !q.active);
  const ctl = controls.data ?? null;

  // The lead: how many questions you're in, how many you're missing.
  const answered = activeQueries.filter((q) => Object.keys(q.latest_results).length > 0);
  const named = answered.filter((q) => Object.values(q.latest_results).some((r) => r.brand_mentioned));
  const missing = answered.length - named.length;
  const firstMissing = answered.find((q) => !Object.values(q.latest_results).some((r) => r.brand_mentioned));
  const missedOk = firstMissing
    ? Object.values(firstMissing.latest_results).find((r) => r.status === "ok")
    : undefined;
  const lead =
    queries.length === 0
      ? { tells: "No questions set up yet.", act: "Your EverPresent contact drafts them with you.", tone: "neutral" as const }
      : answered.length === 0
        ? {
            tells: `${activeQueries.length} questions tracked, no answers yet.`,
            act: "Pause any question a buyer wouldn't ask.",
            tone: "neutral" as const,
          }
        : missing === 0
          ? {
              tells: `Named in the latest answer to all ${answered.length} questions.`,
              act: "Hold what's winning.",
              tone: "good" as const,
            }
          : {
              tells: `Named in ${named.length} of ${answered.length} questions; missing from ${missing}.`,
              act: "Read a missed answer; the rival it names is who you're losing to.",
              href: missedOk ? `/dashboard/runs/${missedOk.run_id}/results/${missedOk.result_id}` : undefined,
              hrefLabel: "Read one",
              tone: (missing > named.length ? "bad" : "neutral") as "good" | "bad" | "neutral",
            };

  return (
    <main className="mx-auto max-w-[1400px] px-6 pb-16">
      <DashNav active="Queries" isSuperadmin={me.data?.is_superadmin} withDateRange />
      <ScreenLead screen="queries" {...lead} />

      <section className="card p-4">
        <h2 className="mb-3 text-sm font-medium text-[var(--text-2)]">
          Questions
        </h2>
        {queries.length === 0 ? (
          <p className="text-sm text-[var(--text-3)]">No queries configured.</p>
        ) : (
          <div className="overflow-x-auto">
            <table className="w-full text-left text-sm min-w-[760px]">
              <thead className="text-[var(--text-2)]">
                <tr>
                  <th className="py-2 pr-4">Question</th>
                  <th className="pr-4">Set</th>
                  <th className="pr-4">Searches web</th>
                  <th className="pr-4">Named</th>
                  <th className="pr-4">API</th>
                  <th className="pr-4">Website</th>
                  <th className="pr-4">Compare</th>
                  <th className="pr-4">Personas</th>
                  <th></th>
                  <th></th>
                </tr>
              </thead>
              <tbody>
                {activeQueries.map((query) => {
                  const surfaces = Object.entries(query.latest_results);
                  const modeA = surfaces.filter(([, r]) => r.mode === "A");
                  const modeB = surfaces.filter(([, r]) => r.mode === "B");
                  const comparable =
                    modeA.find(([, r]) => r.status === "ok") &&
                    modeB.find(([, r]) => r.status === "ok");
                  const isNamed = surfaces.some(([, r]) => r.brand_mentioned);
                  const anyOk = surfaces.find(([, r]) => r.status === "ok")?.[1];
                  return (
                    <tr key={query.id} className="border-t border-[var(--border)] align-top">
                      <td className="max-w-md py-3 pr-4 font-medium">
                        {query.text}
                        {query.branded && (
                          <span
                            className="chip ml-2 align-middle"
                            title="Branded query. Measured on the Brand tab and excluded from competitive visibility."
                          >
                            branded
                          </span>
                        )}
                      </td>
                      <td className="pr-4 text-[var(--text-2)]">{humanize(query.corpus_tag)}</td>
                      <td className="pr-4">
                        <ClassificationChip classification={query.classification} />
                      </td>
                      <td className="pr-4">
                        {surfaces.length === 0 ? (
                          <span className="text-[var(--text-3)]">—</span>
                        ) : isNamed ? (
                          <span className="font-medium">✓ yes</span>
                        ) : (
                          <span className="bp-neg text-xs">✗ no</span>
                        )}
                      </td>
                      <td className="pr-4">
                        <ModeLinks entries={modeA} />
                      </td>
                      <td className="pr-4">
                        <ModeLinks entries={modeB} />
                      </td>
                      <td>
                        {comparable ? (
                          <Link
                            href={`/dashboard/compare?a=${
                              modeA.find(([, r]) => r.status === "ok")![1].result_id
                            }&b=${modeB.find(([, r]) => r.status === "ok")![1].result_id}`}
                            className="text-xs text-[var(--accent)] hover:underline"
                          >
                            API vs website
                          </Link>
                        ) : (
                          <span className="text-xs text-[var(--text-3)]">—</span>
                        )}
                      </td>
                      <td className="pr-4">
                        {ctl ? (
                          <PersonaPicker
                            id={query.id}
                            chosen={query.persona_segments ?? []}
                            controls={ctl}
                          />
                        ) : (
                          <span className="text-xs text-[var(--text-3)]">—</span>
                        )}
                      </td>
                      <td className="pr-3">
                        {surfaces.length > 0 && !isNamed && !query.branded && (
                          <AddToPlan
                            gapRef={`query:${query.id}`}
                            title={`Win “${short(query.text)}”`}
                            actionText={`Not named in the latest answers to “${query.text}”.`}
                            link={
                              anyOk
                                ? `/dashboard/runs/${anyOk.run_id}/results/${anyOk.result_id}`
                                : "/dashboard/queries"
                            }
                            queryText={query.text}
                          />
                        )}
                      </td>
                      <td>
                        <ActiveToggle id={query.id} active={true} />
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
        {ctl && ctl.selective && ctl.unlock_plan && (
          <p className="mt-3 text-xs text-[var(--text-3)]">
            Greyed personas open up on {ctl.unlock_plan}.
          </p>
        )}
      </section>

      {pausedQueries.length > 0 && (
        <section className="card mt-6 p-4">
          <h2 className="mb-3 text-sm font-medium text-[var(--text-2)]">Paused questions</h2>
          <table className="w-full text-left text-sm">
            <thead className="text-[var(--text-2)]">
              <tr>
                <th className="py-2 pr-4">Question</th>
                <th className="pr-4">Set</th>
                <th className="pr-4">Paused</th>
                <th></th>
              </tr>
            </thead>
            <tbody>
              {pausedQueries.map((query) => (
                <tr key={query.id} className="border-t border-[var(--border)] align-top">
                  <td className="max-w-md py-3 pr-4 text-[var(--text-2)]">{query.text}</td>
                  <td className="pr-4 text-[var(--text-3)]">{humanize(query.corpus_tag)}</td>
                  <td className="pr-4 text-xs text-[var(--text-3)]">
                    {query.paused_at
                      ? `${query.paused_at.slice(0, 10)} by ${query.paused_by === "admin" ? "EverPresent" : "you"}`
                      : "inactive"}
                  </td>
                  <td>
                    <ActiveToggle id={query.id} active={false} />
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </section>
      )}
    </main>
  );
}
