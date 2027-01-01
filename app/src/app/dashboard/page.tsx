import Link from "next/link";
import {
  apiFetch,
  rangeQuery,
  type Briefing,
  type EngineModesPayload,
  type Me,
  type OverviewPayload,
  type Run,
  type TenantSummary,
} from "@/lib/api";
import { DashNav } from "@/components/dash-nav";
import { ModeStack } from "@/components/engine-modes";
import { Delta, Emph } from "@/components/ui";
import { NoOrgNotice } from "@/components/no-org-notice";
import { TrendChart, HBars } from "@/components/charts";
import { entityColors, fmtDate, OTHER_COLOR } from "@/lib/viz";
import { Sparkline } from "@/components/sparkline";
import { BriefingBlock } from "./briefing";

const VERDICT_LABEL: Record<Briefing["winning"]["verdict"], string> = {
  gaining: "Gaining",
  losing: "Losing ground",
  holding: "Holding steady",
  baseline: "Building baseline",
  unknown: "Not measured yet",
};

const REPORTS: [string, string][] = [
  ["Client report (PDF)", "/dashboard/reports/summary.pdf"],
  ["Data workbook (Excel)", "/dashboard/reports/report.xlsx"],
  ["Results CSV", "/dashboard/reports/results.csv"],
  ["Visibility CSV", "/dashboard/reports/visibility.csv"],
];

/**
 * The Overview answers one question first: how often do AI answers name you?
 * One figure, the verdict, the reasons, and this week's list. Everything
 * else on the page is the detail behind that figure, in the order a client
 * would ask for it, and the downloads come last.
 */
export default async function OverviewPage({
  searchParams,
}: {
  searchParams: Promise<{ from?: string; to?: string }>;
}) {
  const { from, to } = await searchParams;
  const [me, tenant, overview, engineModes, briefing] = await Promise.all([
    apiFetch<Me>("/api/me"),
    apiFetch<TenantSummary>("/api/tenant"),
    apiFetch<OverviewPayload>(`/api/tenant/overview${rangeQuery(from, to)}`),
    apiFetch<EngineModesPayload>(
      `/api/tenant/engine-modes${rangeQuery(from, to)}`,
    ),
    apiFetch<Briefing>("/api/tenant/briefing"),
  ]);

  if (!tenant.data) {
    return (
      <NoOrgNotice
        active="Overview"
        isSuperadmin={me.data?.is_superadmin}
        detail={tenant.error}
      />
    );
  }

  const data = overview.data;
  const brand = data?.brand_name ?? tenant.data.brand_name ?? tenant.data.name;
  const competitorNames = data
    ? [...new Set(data.trend.flatMap((t) => [
        ...Object.keys(t.competitors),
        ...Object.keys(t.competitor_mention_rates ?? {}),
      ]))]
    : [];
  // Rank rivals by share of voice so the chart shows the ones that matter.
  const shareOf = (name: string) => data?.share_of_voice[name] ?? 0;
  const rivalsByShare = [...competitorNames].sort(
    (a, b) => shareOf(b) - shareOf(a) || a.localeCompare(b),
  );
  const colors = entityColors(brand, rivalsByShare);

  // The chart plots the mention rate (percent of answers that name each
  // brand), the same measure as the headline, with the brand's 95% range.
  // The composite score is not plotted: its weights are a judgement.
  const RANGE_LOW = "95% range (low)";
  const RANGE_HIGH = "95% range (high)";
  const trendRows =
    data?.trend
      .filter((point) => point.mention_rate)
      .map((point) => ({
        date: point.date,
        [brand]: point.mention_rate!.rate,
        [RANGE_LOW]: point.mention_rate!.low,
        [RANGE_HIGH]: point.mention_rate!.high,
        ...(point.competitor_mention_rates ?? {}),
      })) ?? [];
  const trendSeries = [brand, ...rivalsByShare]
    .filter((name) => colors.has(name))
    .map((name) => ({ name, color: colors.get(name)! }));

  const sovItems = data
    ? Object.entries(data.share_of_voice)
        .sort((a, b) => b[1] - a[1])
        .map(([label, value]) => ({
          label,
          value,
          color: colors.get(label) ?? OTHER_COLOR,
        }))
    : [];

  const hasData = (data?.trend.length ?? 0) > 0;

  // Share-of-voice honours the picked range; the label must follow it rather
  // than always claiming "30 days" (the trailing default only applies when no
  // range is set).
  const sovRangeLabel =
    from && to
      ? `${from} to ${to}`
      : from
        ? `since ${from}`
        : to
          ? `through ${to}`
          : "last 30 days";

  // The downloads follow the picked range, like everything else on the page.
  const reportRange = (() => {
    const p = new URLSearchParams();
    if (from) p.set("from", from);
    if (to) p.set("to", to);
    const qs = p.toString();
    return qs ? `?${qs}` : "";
  })();

  const modes = engineModes.data;
  const aio = data?.aio ?? {
    queries_measured: 0,
    queries_with_aio: 0,
    aio_share_pct: 0,
    brand_cited_in_aio: 0,
  };
  const composite = modes?.composite ?? null;
  const mr = data?.mention_rate;
  const measured = !!mr && mr.answers > 0;
  const b = briefing.data;
  const verdict: Briefing["winning"]["verdict"] = b
    ? b.winning.verdict
    : !measured
      ? "unknown"
      : mr.change.verdict === "up"
        ? "gaining"
        : mr.change.verdict === "down"
          ? "losing"
          : mr.change.verdict === "no real change"
            ? "holding"
            : "baseline";
  const topRival = b?.winning.top_rival
    ? b.winning.top_rival
    : rivalsByShare[0]
      ? { name: rivalsByShare[0], share: shareOf(rivalsByShare[0]) }
      : null;
  const lastMeasured = fmtDate(composite?.date ?? data?.latest?.date);
  const alerts = data?.alerts ?? [];

  // Before the first run there is nothing to score, so the page says what
  // happens next instead of showing dashes. The runs list is only fetched in
  // that state.
  const runs = !hasData ? (await apiFetch<Run[]>("/api/tenant/runs")).data ?? [] : [];

  return (
    <main className="mx-auto max-w-[1400px] px-6 pb-16">
      <DashNav
        active="Overview"
        isSuperadmin={me.data?.is_superadmin}
        withDateRange
      />

      {!hasData ? (
        <FirstWeek tenant={tenant.data} runs={runs} />
      ) : (
        <>
          {/* 1. The one number. */}
          <section className="blueprint mb-6 grid-cols-1 lg:grid-cols-12">
            <div className="p-6 lg:col-span-7">
              <div className="flex flex-wrap items-center gap-2">
                <span className="bp-label">{brand} · Named in AI answers</span>
                <span
                  className={`pill ${
                    verdict === "gaining"
                      ? "pill-good"
                      : verdict === "losing"
                        ? "pill-bad"
                        : ""
                  }`}
                >
                  {VERDICT_LABEL[verdict]}
                  {measured &&
                  mr.change.delta !== null &&
                  (mr.change.verdict === "up" || mr.change.verdict === "down")
                    ? ` · ${mr.change.verdict === "up" ? "+" : "−"}${Math.abs(mr.change.delta)} pts`
                    : ""}
                </span>
              </div>
              <div className="ep-hero-figure mt-4">
                {measured ? (
                  <>
                    {mr.rate}
                    <small>%</small>
                  </>
                ) : (
                  "—"
                )}
              </div>
              <p className="mt-3 max-w-xl text-[14px] leading-relaxed text-[var(--text)]">
                <Emph text={b?.winning.line || (measured ? `Named in ${mr.rate}% of AI answers.` : "Awaiting the first run.")} />
              </p>
              {b?.focus && (
                <p className="mt-3 text-[13px] text-[var(--text-2)]">
                  <span className="font-semibold text-[var(--text)]">Focus: </span>
                  {b.focus}
                </p>
              )}
            </div>
            <div className="bp-stack lg:col-span-5">
              <div className="p-5">
                <div className="flex items-baseline justify-between">
                  <span className="bp-label">Trend</span>
                  <span className="text-xs text-[var(--text-3)]">
                    {fmtDate(data!.trend[0].date)} – {fmtDate(data!.trend[data!.trend.length - 1].date)}
                  </span>
                </div>
                <div className="mt-3">
                  <Sparkline
                    values={trendRows.map((t) => Number(t[brand]))}
                    label={`${brand} mention rate over time`}
                  />
                </div>
              </div>
              <div className="grid grid-cols-3 gap-px bg-[var(--line)] [&>*]:bg-[var(--surface)]">
                <div className="px-5 py-4">
                  <div className="bp-label">Share of voice</div>
                  <div className="bp-metric mt-1.5 text-[22px]">
                    {data && data.share_of_voice[brand] !== undefined
                      ? `${data.share_of_voice[brand]}%`
                      : "—"}
                  </div>
                </div>
                <div className="px-5 py-4">
                  <div className="bp-label">Top rival</div>
                  <div className="mt-1.5 truncate text-[15px] font-semibold tracking-[-0.02em]">
                    {topRival?.name ?? "—"}
                  </div>
                  {topRival && (
                    <div className="text-[11px] tabular-nums text-[var(--text-3)]">
                      {topRival.share}% share
                    </div>
                  )}
                </div>
                <div className="px-5 py-4">
                  <div className="bp-label">Last measured</div>
                  <div className="mt-1.5 text-[15px] font-semibold tracking-[-0.02em]">
                    {lastMeasured || "—"}
                  </div>
                </div>
              </div>
            </div>
          </section>

          {/* 2. Why, and what to do this week. */}
          {b ? (
            <BriefingBlock b={b} alerts={alerts} />
          ) : (
            alerts.length > 0 && <AlertsList alerts={alerts} />
          )}

          {/* 3. The numbers behind it. */}
          <h2 className="mb-3 mt-10 text-[15px] font-semibold tracking-[-0.01em]">The numbers behind it</h2>

          {/* Asymmetric row: trend (8) + mode stack (4). */}
          <section className="blueprint mb-6 grid-cols-1 lg:grid-cols-12">
            <div className="lg:col-span-8">
              <div className="bp-bar">
                <span>Mention rate trend</span>
                <span>% of answers naming each brand · your 95% range dotted</span>
              </div>
              <div className="p-4">
                {trendRows.length >= 2 ? (
                  <TrendChart
                    data={trendRows}
                    series={trendSeries}
                    band={{ low: RANGE_LOW, high: RANGE_HIGH, color: colors.get(brand) ?? "var(--text-3)" }}
                  />
                ) : (
                  <p className="py-16 text-center text-sm text-[var(--text-3)]">After the second run.</p>
                )}
              </div>
            </div>
            <div className="bp-stack lg:col-span-4">
              {modes?.observed ? (
                <ModeStack data={modes} aio={aio} />
              ) : (
                <div className="p-3 text-sm text-[var(--text-2)]">After the next run.</div>
              )}
            </div>
          </section>

          {/* Asymmetric row: share of voice (7) + movers table (5). */}
          <section className="blueprint mb-6 grid-cols-1 lg:grid-cols-12">
            <div className="lg:col-span-7">
              <div className="bp-bar">
                <span>Share of voice</span>
                <span>{sovRangeLabel}</span>
              </div>
              <div className="p-4">
                <HBars
                  items={sovItems}
                  max={Math.max(...sovItems.map((s) => s.value), 1)}
                  unit="%"
                />
              </div>
            </div>
            <div className="lg:col-span-5">
              <div className="bp-bar">
                <span>Biggest movers · visibility score</span>
                {/* The API compares the last two days that have a run, not
                    yesterday: with three runs a week they are days apart. */}
                <span>
                  {trendRows.length >= 2
                    ? `${fmtDate(trendRows[trendRows.length - 1].date)} vs ${fmtDate(trendRows[trendRows.length - 2].date)}, the run day before`
                    : "vs the previous run day"}
                </span>
              </div>
              {data!.movers.length === 0 ? (
                <p className="p-4 text-sm text-[var(--text-2)]">After the second run.</p>
              ) : data!.movers.every((m) => m.delta === 0) ? (
                <p className="p-4 text-sm text-[var(--text-2)]">No change.</p>
              ) : (
                <table className="bp-table w-full">
                  <thead>
                    <tr>
                      <th>Brand</th>
                      <th className="text-right">Change</th>
                      <th className="text-right">Before</th>
                      <th className="text-right">After</th>
                    </tr>
                  </thead>
                  <tbody>
                    {data!.movers
                      .filter((m) => m.delta !== 0)
                      .map((mover) => (
                        <tr key={mover.label}>
                          <td>{mover.label}</td>
                          <td className="text-right">
                            <Delta value={mover.delta} />
                          </td>
                          <td className="text-right font-mono">{mover.before}</td>
                          <td className="text-right font-mono">{mover.after}</td>
                        </tr>
                      ))}
                  </tbody>
                </table>
              )}
            </div>
          </section>

          {/* 4. Take it with you. */}
          <section className="flex flex-wrap items-center gap-2 border-t border-[var(--line)] pt-5">
            <span className="mr-2 text-[13px] font-medium text-[var(--text-2)]">Reports</span>
            {from || to ? (
              <span className="mr-1 text-[12.5px] text-[var(--text-3)]">for {sovRangeLabel}</span>
            ) : null}
            {REPORTS.map(([label, href]) => (
              <a key={href} href={`${href}${reportRange}`} className="btn btn-ghost px-3 text-[12.5px]">
                {label} <span aria-hidden>↓</span>
              </a>
            ))}
          </section>
        </>
      )}
    </main>
  );
}

/** "What changed" on its own, for the rare case the briefing endpoint is down. */
function AlertsList({ alerts }: { alerts: NonNullable<OverviewPayload["alerts"]> }) {
  return (
    <section className="blueprint mb-6 grid-cols-1">
      <div>
        <div className="bp-bar">
          <span>What changed</span>
          <span>{alerts.length}</span>
        </div>
        <ul>
          {alerts.map((a, i) => (
            <li
              key={i}
              className="flex items-start gap-3 border-t border-[var(--line)] px-4 py-2.5 text-[13px] first:border-t-0"
            >
              <span
                className={`bp-label shrink-0 px-1.5 ${
                  a.severity === "high" ? "bp-neg" : a.severity === "good" ? "bp-mark" : ""
                }`}
              >
                {a.severity === "high" ? "Act" : a.severity === "good" ? "Win" : "Watch"}
              </span>
              <span className="text-[var(--text)]">{a.text}</span>
            </li>
          ))}
        </ul>
      </div>
    </section>
  );
}

/**
 * Before the first completed run: the four steps of the first week, with the
 * ones already done ticked, instead of a page of dashes.
 */
function FirstWeek({ tenant, runs }: { tenant: TenantSummary; runs: Run[] }) {
  const latest = runs[0] ?? null;
  const live = latest && (latest.status === "pending" || latest.status === "running");
  const failed = latest && (latest.status === "failed" || latest.status === "capped" || latest.status === "gated");
  const setUp = tenant.counts.queries > 0;
  const steps: { title: string; body: string; state: "done" | "now" | "next" }[] = [
    {
      title: "Questions chosen",
      body: setUp
        ? `${tenant.counts.queries} questions, ${tenant.counts.competitors} competitors.`
        : "Drafted with your EverPresent contact.",
      state: setUp ? "done" : "now",
    },
    {
      title: "First run",
      body: live ? "Running now." : failed ? "Hit a problem; it resumes where it stopped." : latest ? "Finished; answers are being processed." : "Every engine you turned on gets asked.",
      state: setUp ? (latest ? "done" : "now") : "next",
    },
    {
      title: "First number",
      body: "How often AI answers name you.",
      state: setUp && latest && !live && !failed ? "now" : "next",
    },
    { title: "Trend", body: "After the second run.", state: "next" },
  ];
  return (
    <section className="blueprint grid-cols-1 lg:grid-cols-12">
      <div className="p-6 lg:col-span-5">
        <span className="bp-label">{tenant.brand_name ?? tenant.name} · Named in AI answers</span>
        <div className="ep-hero-figure mt-4 text-[var(--text-3)]">—</div>
        <p className="mt-3 max-w-md text-[14px] leading-relaxed text-[var(--text)]">Your first week.</p>
        <p className="mt-4 text-[13px] text-[var(--text-2)]">
          <Link href="/dashboard/queries" className="bp-link">
            See your questions
          </Link>
          <span className="px-2 text-[var(--border-strong)]">·</span>
          <Link href="/dashboard/runs" className="bp-link">
            See runs
          </Link>
        </p>
      </div>
      <ol className="lg:col-span-7">
        {steps.map((s, i) => (
          <li
            key={s.title}
            className={`flex gap-4 border-t border-[var(--line)] px-6 py-4 first:border-t-0 lg:first:border-t-0 ${
              s.state === "next" ? "opacity-60" : ""
            }`}
          >
            <span
              className={`mt-0.5 grid h-6 w-6 shrink-0 place-items-center rounded-full text-[11.5px] font-semibold tabular-nums ${
                s.state === "done"
                  ? "bg-[var(--accent)] text-white"
                  : s.state === "now"
                    ? "border-2 border-[var(--accent)] text-[var(--text)]"
                    : "bg-[var(--plane-2)] text-[var(--text-2)]"
              }`}
              aria-label={s.state === "done" ? "done" : s.state === "now" ? "in progress" : "next"}
            >
              {s.state === "done" ? "✓" : i + 1}
            </span>
            <span className="min-w-0">
              <span className="block text-[14px] font-semibold">
                {s.title}
                {s.state === "now" && (
                  <span className="ml-2 text-[11.5px] font-medium text-[var(--accent-display)]">
                    now
                  </span>
                )}
              </span>
              <span className="mt-0.5 block text-[13px] leading-relaxed text-[var(--text-2)]">
                {s.body}
              </span>
            </span>
          </li>
        ))}
      </ol>
    </section>
  );
}
