import type { ReactNode } from "react";
import {
  apiFetch,
  rangeQuery,
  type Analysis,
  type AnalysisHalf,
  type AnalysisMover,
  type AnalysisVersus,
  type Me,
  type RateChange,
} from "@/lib/api";
import { DashNav } from "@/components/dash-nav";
import { NoOrgNotice } from "@/components/no-org-notice";
import { PageLead } from "@/components/page-lead";
import { Delta } from "@/components/ui";

const pct = (v: number | null | undefined) => (v === null || v === undefined ? "–" : `${v}%`);
const half = (h: AnalysisHalf) =>
  h.answers ? `${pct(h.rate)} (${h.mentioned}/${h.answers})` : "no answers";
const signed = (v: number | null | undefined, digits = 1) =>
  v === null || v === undefined ? "–" : `${v > 0 ? "+" : ""}${v.toFixed(digits)}`;

/** The dashboards' test result in words: only "up"/"down" are real moves. */
function Verdict({ change }: { change: RateChange }) {
  if (change.verdict === "up" || change.verdict === "down") {
    return (
      <span className="whitespace-nowrap">
        <Delta value={change.delta} unit=" pts" digits={1} />{" "}
        <span className="text-xs text-[var(--text-3)]">real change</span>
      </span>
    );
  }
  return (
    <span className="text-xs text-[var(--text-3)]">
      {change.verdict === "no real change" ? "within noise" : "not enough data"}
    </span>
  );
}

function Block({ title, intro, children }: { title: string; intro: ReactNode; children: ReactNode }) {
  return (
    <section className="card mb-6 p-4">
      <h2 className="text-[15px] font-semibold tracking-[-0.01em]">{title}</h2>
      <p className="mb-4 mt-1 max-w-3xl text-sm text-[var(--text-2)]">{intro}</p>
      {children}
    </section>
  );
}

/** A block's "not enough data" state: the reason, in the block's place. */
function Thin({ reason }: { reason: string | null }) {
  return (
    <p className="card-inset p-4 text-sm text-[var(--text-2)]">
      Not enough data. {reason ?? ""}
    </p>
  );
}

function MoverRows({ rows }: { rows: AnalysisMover[] }) {
  return (
    <>
      {rows.map((m) => (
        <tr key={m.query}>
          <td className="max-w-md">{m.query}</td>
          <td>{half(m.first)}</td>
          <td>{half(m.second)}</td>
          <td>{signed(m.contribution, 2)} pts</td>
          <td>
            <Verdict change={m.change} />
          </td>
        </tr>
      ))}
    </>
  );
}

const versus = (v: AnalysisVersus) =>
  v.answers ? `${pct(v.rival_only)} / ${pct(v.brand_only)}` : "–";

export default async function AnalysisPage({
  searchParams,
}: {
  searchParams: Promise<{ from?: string; to?: string }>;
}) {
  const { from, to } = await searchParams;
  const [me, res] = await Promise.all([
    apiFetch<Me>("/api/me"),
    apiFetch<Analysis>(`/api/tenant/analysis${rangeQuery(from, to)}`),
  ]);
  if (res.status === 403) {
    return <NoOrgNotice active="Analysis" isSuperadmin={me.data?.is_superadmin} detail={res.error} />;
  }
  const d = res.data;
  if (!d || d.headline.answers === 0) {
    return (
      <main className="mx-auto max-w-[1400px] px-6 pb-16">
        <DashNav active="Analysis" isSuperadmin={me.data?.is_superadmin} withDateRange />
        <PageLead
          tells="No answers in this window yet, so there is nothing to analyse."
          act="Come back after the first completed run, or widen the date range."
        />
      </main>
    );
  }

  const m = d.movement;
  const g = d.generalisation;
  const v = m.verdict?.verdict ?? "not enough data";
  const moved = v === "up" || v === "down";
  const topMover = moved ? (v === "up" ? m.movers?.up[0] : m.movers?.down[0]) : undefined;
  const lead = {
    tells: !m.ready
      ? `You are named in ${d.headline.rate}% of answers; the window has only one half to compare.`
      : moved
        ? `Your mention rate went ${v} ${Math.abs(m.verdict?.delta ?? 0)} points with the question mix held fixed.`
        : v === "no real change"
          ? `Your mention rate is ${d.headline.rate}%; the move between the two halves is within noise.`
          : `Your mention rate is ${d.headline.rate}%; there are too few answers to test a change.`,
    act: topMover
      ? `Start with "${topMover.query}": it moved the number most.`
      : m.spans_break
        ? "Read the change with care: an engine changed inside this window."
        : "Nothing to act on here; keep the runs going.",
    tone: (v === "down" ? "bad" : v === "up" ? "good" : "neutral") as "good" | "bad" | "neutral",
    href: topMover ? "/dashboard/queries" : undefined,
    hrefLabel: "Queries",
  };

  return (
    <main className="mx-auto max-w-[1400px] px-6 pb-16">
      <DashNav active="Analysis" isSuperadmin={me.data?.is_superadmin} withDateRange />
      <PageLead {...lead} />

      <p className="mb-6 text-xs text-[var(--text-3)]">
        {d.window.start} to {d.window.end}, split at {d.window.split}. {d.headline.answers} answers
        to {d.headline.prompts} questions
        {d.segment === "generic" ? ", generic answers only" : ""}. Engines are pooled by audience
        weight, as on the Overview.
      </p>

      <Block
        title="What moved the number"
        intro={
          <>
            The pooled rate in each half of the window, and where the difference comes from.
            &quot;Mix held fixed&quot; compares each question with itself on each engine; &quot;mix&quot; is the
            part that comes only from which questions and engines were answered in each half.
          </>
        }
      >
        {m.spans_break && (
          <div className="card-inset mb-4 p-3 text-sm">
            <p className="font-medium">The comparison spans a break.</p>
            <ul className="mt-1 space-y-1 text-[var(--text-2)]">
              {m.breaks.map((b) => (
                <li key={`${b.date}-${b.surface}`}>
                  {b.date} · {b.label}: {b.note}
                </li>
              ))}
            </ul>
          </div>
        )}
        {!m.ready ? (
          <Thin reason={m.reason} />
        ) : (
          <>
            <p className="mb-3 text-sm">
              First half {half(m.first)}, second half {half(m.second)}: a move of{" "}
              <strong>{signed(m.change, 2)} points</strong>. Of that, {signed(m.within, 2)} is change
              within the same questions and {signed(m.mix, 2)} is mix.{" "}
              {m.verdict && (
                <>
                  Tested: <Verdict change={m.verdict} />.
                </>
              )}
            </p>
            <div className="overflow-x-auto">
              <table className="bp-table w-full">
                <thead>
                  <tr>
                    <th>Engine</th>
                    <th>Share of pool</th>
                    <th>First half</th>
                    <th>Second half</th>
                    <th>Mix held fixed</th>
                    <th>Mix</th>
                    <th>Total</th>
                    <th>Its own test</th>
                  </tr>
                </thead>
                <tbody>
                  {(m.families ?? []).map((f) => (
                    <tr key={f.family}>
                      <td>{f.label}</td>
                      <td>{pct(f.share_pct)}</td>
                      <td>{half(f.first)}</td>
                      <td>{half(f.second)}</td>
                      <td>{signed(f.within, 2)} pts</td>
                      <td>{signed(f.mix, 2)} pts</td>
                      <td>{signed(f.total, 2)} pts</td>
                      <td>
                        <Verdict change={f.change} />
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <p className="mt-2 text-xs text-[var(--text-3)]">
              The engine lines are rounded one by one, so they can differ from the totals above by
              a hundredth of a point.
            </p>

            <h3 className="mb-2 mt-5 text-sm font-medium text-[var(--text-2)]">
              Questions that moved it most
            </h3>
            {(m.movers?.up.length ?? 0) + (m.movers?.down.length ?? 0) === 0 ? (
              <p className="text-sm text-[var(--text-2)]">
                No question answered in both halves moved.
              </p>
            ) : (
              <div className="overflow-x-auto">
                <table className="bp-table w-full">
                  <thead>
                    <tr>
                      <th>Question</th>
                      <th>First half</th>
                      <th>Second half</th>
                      <th>Contribution</th>
                      <th>Its own test</th>
                    </tr>
                  </thead>
                  <tbody>
                    <MoverRows rows={m.movers?.up ?? []} />
                    <MoverRows rows={m.movers?.down ?? []} />
                  </tbody>
                </table>
              </div>
            )}
            <p className="mt-2 text-xs text-[var(--text-3)]">
              {m.questions_compared} question{m.questions_compared === 1 ? "" : "s"} answered in both
              halves
              {m.questions_one_half_only
                ? `; ${m.questions_one_half_only} answered in one half only, counted under mix`
                : ""}
              . A question marked &quot;within noise&quot; or &quot;not enough data&quot; contributed to the
              arithmetic but has not shown a real move of its own.
            </p>
          </>
        )}
      </Block>

      <Block
        title="How far the number generalises"
        intro="Two ranges around the same rate. They answer different questions, and the second is usually wider."
      >
        {!g.ready ? (
          <Thin reason={g.reason} />
        ) : (
          <>
            <div className="overflow-x-auto">
              <table className="bp-table w-full">
                <thead>
                  <tr>
                    <th>Range</th>
                    <th>95% range</th>
                    <th>What it means</th>
                  </tr>
                </thead>
                <tbody>
                  <tr>
                    <td className="whitespace-nowrap">Same questions</td>
                    <td className="whitespace-nowrap">
                      {pct(g.answer_range.low)} to {pct(g.answer_range.high)}
                    </td>
                    <td className="text-[var(--text-2)]">{g.answer_range.meaning}</td>
                  </tr>
                  <tr>
                    <td className="whitespace-nowrap">Other questions like these</td>
                    <td className="whitespace-nowrap">
                      {g.question_range
                        ? `${pct(g.question_range.low)} to ${pct(g.question_range.high)}`
                        : "cannot be estimated"}
                    </td>
                    <td className="text-[var(--text-2)]">
                      {g.question_range ? g.question_range.meaning : g.question_range_reason}
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>
            <p className="mt-3 text-sm text-[var(--text-2)]">
              Rate {g.rate}% from {g.answers} answers to {g.questions} question
              {g.questions === 1 ? "" : "s"}.
              {g.effective_answers !== null && (
                <>
                  {" "}
                  Answers to one question tend to agree with each other, so for the second range
                  those {g.answers} answers carry about as much information as{" "}
                  {g.effective_answers} independent ones.
                </>
              )}
              {g.question_range && (
                <> The second range comes from resampling the questions {g.draws} times.</>
              )}
            </p>
          </>
        )}
      </Block>

      <Block
        title="API and app agreement"
        intro="Where one question was measured both through an engine's API and in its consumer web app: do the two agree on whether you are named, and do they cite the same sites?"
      >
        {!d.api_vs_app.ready ? (
          <Thin reason={d.api_vs_app.reason} />
        ) : (
          <div className="overflow-x-auto">
            <table className="bp-table w-full">
              <thead>
                <tr>
                  <th>Engine</th>
                  <th>Questions compared</th>
                  <th>Agree on naming you</th>
                  <th>Both / API only / app only / neither</th>
                  <th>Kappa</th>
                  <th>Cited sites in common</th>
                </tr>
              </thead>
              <tbody>
                {d.api_vs_app.pairs.map((p) => (
                  <tr key={p.api_surface}>
                    <td>{p.label}</td>
                    <td>
                      {p.questions}
                      {p.forced_excluded > 0 && (
                        <span className="block text-xs text-[var(--text-3)]">
                          {p.forced_excluded} forced-search API answers left out
                        </span>
                      )}
                    </td>
                    <td>
                      {p.agreement
                        ? `${pct(p.agreement.rate)} (${pct(p.agreement.low)} to ${pct(p.agreement.high)})`
                        : "not enough data"}
                    </td>
                    <td>
                      {p.questions
                        ? `${p.both_named} / ${p.api_only} / ${p.web_only} / ${p.neither}`
                        : "–"}
                    </td>
                    <td>
                      {p.kappa !== null
                        ? p.kappa.toFixed(2)
                        : p.questions >= p.kappa_min_questions
                          ? "undefined (no variation)"
                          : `needs ${p.kappa_min_questions} questions`}
                    </td>
                    <td>
                      {p.citation_overlap
                        ? `${pct(p.citation_overlap.mean_jaccard)} over ${p.citation_overlap.questions} question${p.citation_overlap.questions === 1 ? "" : "s"}`
                        : "no citations to compare"}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
        <p className="mt-3 text-xs text-[var(--text-3)]">
          A question counts as naming you on a side when at least one of that side&apos;s answers
          does. Kappa is agreement beyond chance: 1 is full agreement, 0 is what chance alone gives.
          Cited sites in common is shared sites over all sites cited by either side, averaged over
          questions. API answers sent with a forced search are left out, because that is not what
          the app shows. {d.api_vs_app.limit} Gemini has no web capture to compare with.
        </p>
      </Block>

      <Block
        title="Rivals on the move"
        intro="Each tracked rival's rate in the two halves, pooled and tested the same way as your own, biggest gain first."
      >
        {!d.rivals.ready ? (
          <Thin reason={d.rivals.reason} />
        ) : (
          <>
            <div className="overflow-x-auto">
              <table className="bp-table w-full">
                <thead>
                  <tr>
                    <th>Rival</th>
                    <th>First half</th>
                    <th>Second half</th>
                    <th>Move</th>
                    <th>Tested</th>
                    <th>Rival only / you only, first half</th>
                    <th>Rival only / you only, second half</th>
                  </tr>
                </thead>
                <tbody>
                  {d.rivals.rivals.map((r) => (
                    <tr key={r.name}>
                      <td>{r.name}</td>
                      <td>{pct(r.first.rate)}</td>
                      <td>{pct(r.second.rate)}</td>
                      <td>{r.delta === null ? "–" : `${signed(r.delta)} pts`}</td>
                      <td>
                        <Verdict change={r.change} />
                      </td>
                      <td>{versus(r.head_to_head.first)}</td>
                      <td>{versus(r.head_to_head.second)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <p className="mt-3 text-xs text-[var(--text-3)]">
              &quot;Move&quot; is the difference of the two pooled rates; &quot;Tested&quot; holds the question mix
              fixed, so the two can differ. &quot;Rival only / you only&quot; is the share of all answers
              that name the rival but not you, and you but not the rival (one answer, one vote).
            </p>
          </>
        )}
      </Block>
    </main>
  );
}
