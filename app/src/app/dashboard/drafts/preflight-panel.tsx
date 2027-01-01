"use client";

import { useActionState, useEffect, useState } from "react";
import type { PreflightArmCounts, PreflightOverview, PreflightSummary, PreflightTest } from "@/lib/api";
import { fmtDate } from "@/lib/viz";
import { startPreflight, type PreflightStartState } from "./preflight-actions";

const STATUS_LABEL: Record<PreflightTest["status"], string> = {
  queued: "Waiting to start",
  running: "Running",
  done: "Done",
  failed: "Not completed",
};

const PASTE = "paste";

function isLive(t: PreflightTest): boolean {
  return t.status === "queued" || t.status === "running";
}

function hasSummary(s: PreflightTest["summary"]): s is PreflightSummary {
  return "engines" in s;
}

/** "3 of 4 trials": the count, never a percentage of four. */
function outOf(c: PreflightArmCounts | undefined): string {
  if (!c) return "not run";
  if (c.trials === 0) return "no usable trials";
  return `${c.cited} of ${c.trials} ${c.trials === 1 ? "trial" : "trials"}`;
}

function Result({ test }: { test: PreflightTest }) {
  const dropped = test.rivals.filter((r) => r.loaded === false);
  if (test.status === "failed") {
    return (
      <div className="mt-3 text-[13px] leading-relaxed text-[var(--text-2)]">
        <p>{test.error || "The test did not complete."}</p>
        {dropped.length > 0 && (
          <p className="mt-1 text-xs text-[var(--text-3)]">
            Pages that did not load: {dropped.map((r) => r.label).join(", ")}.
          </p>
        )}
      </div>
    );
  }
  if (!hasSummary(test.summary)) {
    return (
      <p className="mt-3 text-[13px] text-[var(--text-2)]">
        The pages are being fetched and the engines asked. This usually takes a few minutes; the
        result appears here when it is done.
      </p>
    );
  }
  const s = test.summary;
  const both = s.arms.includes("current");
  return (
    <div className="mt-3 flex flex-col gap-3 text-[13px] leading-relaxed text-[var(--text-2)]">
      <ul className="flex flex-col gap-1.5">
        {s.engines.map((e) => {
          const draft = e.arms.draft;
          return (
            <li key={e.engine}>
              <span className="font-medium text-[var(--text)]">{e.label}:</span> cited in{" "}
              {outOf(draft)}
              {both && <> (current page: {outOf(e.arms.current)})</>}
              {draft && draft.trials > 0 && (
                <span className="text-[var(--text-3)]">
                  {" "}
                  · cited first in {draft.cited_first}
                  {draft.mean_rank !== null && `, average place ${draft.mean_rank} among cited pages`}
                  {` · you were named in ${draft.named} of ${draft.trials} answers`}
                  {draft.no_citations > 0 && ` · ${draft.no_citations} answered without citing anything`}
                </span>
              )}
              {draft && draft.failed + draft.skipped > 0 && (
                <span className="text-[var(--text-3)]">
                  {" "}
                  · {draft.failed + draft.skipped} not completed
                </span>
              )}
            </li>
          );
        })}
      </ul>

      {s.comparison && <p>{s.comparison.statement}</p>}
      {!s.comparison && (
        <p className="text-[var(--text-3)]">
          {s.trials_per_arm} trials per engine is a small sample: read it as a first check, not a
          measurement.
        </p>
      )}
      {s.notes.map((n) => (
        <p key={n}>{n}</p>
      ))}
      {s.candidate_truncated && (
        <p>
          Every page in the test is cut to the same length, so only the first{" "}
          {s.candidate_chars_tested.toLocaleString()} characters of your text were tested.
        </p>
      )}

      <div>
        <h4 className="text-xs font-semibold uppercase tracking-wide text-[var(--text-3)]">
          The pages it was up against
        </h4>
        <ul className="mt-1.5 flex flex-col gap-1">
          {s.rivals.map((r) => (
            <li key={r.key} className="flex flex-wrap items-baseline gap-x-2">
              <a href={r.url} target="_blank" rel="noreferrer nofollow" className="bp-link break-all">
                {r.label}
              </a>
              <span className="text-xs text-[var(--text-3)]">
                cited in {r.cited} of {r.trials} answers, first in {r.cited_first}
              </span>
            </li>
          ))}
        </ul>
        {dropped.length > 0 && (
          <p className="mt-1.5 text-xs text-[var(--text-3)]">
            Left out because they did not load: {dropped.map((r) => r.label).join(", ")}.
          </p>
        )}
      </div>

      <p className="rounded-md border border-[var(--border)] bg-[var(--inset)] p-2.5 text-xs">
        {test.caveat}
      </p>
    </div>
  );
}

/**
 * "Test before you ship": put a draft (or pasted text) beside the pages
 * engines already cite for a question and see whether the engines cite it.
 * The standing caveat comes from the API and is shown with the form and with
 * every result: it is a simulation, and it says nothing about retrieval.
 */
export function PreflightPanel({
  overview,
  drafts,
  initialDraftId,
}: {
  overview: PreflightOverview;
  drafts: { id: number; title: string }[];
  initialDraftId: number | null;
}) {
  const [tests, setTests] = useState<PreflightTest[]>(overview.tests);
  const [openId, setOpenId] = useState<number | null>(null);
  const preselected = drafts.some((d) => d.id === initialDraftId) ? `draft:${initialDraftId}` : null;
  const [source, setSource] = useState<string>(
    preselected ?? (drafts.length > 0 ? `draft:${drafts[0].id}` : PASTE),
  );
  const [state, action, pending] = useActionState<PreflightStartState, FormData>(startPreflight, null);

  // A test just started goes to the top of the list, opened.
  useEffect(() => {
    if (state?.ok) {
      const started = state.test;
      setTests((prev) => [started, ...prev.filter((t) => t.id !== started.id)]);
      setOpenId(started.id);
    }
  }, [state]);

  // While a test is waiting or running, ask for its status every few seconds.
  const live = tests.some(isLive);
  useEffect(() => {
    if (!live) return;
    const timer = setInterval(async () => {
      try {
        const res = await fetch("/dashboard/drafts/preflight", { cache: "no-store" });
        if (!res.ok) return;
        const body = (await res.json()) as { tests: PreflightTest[] };
        setTests(body.tests);
      } catch {
        // Keep what is shown; the next tick tries again.
      }
    }, 5000);
    return () => clearInterval(timer);
  }, [live]);

  return (
    <section id="preflight" className="card mb-6 scroll-mt-24 p-4">
      <h2 className="text-sm font-semibold text-[var(--text)]">Test before you ship</h2>
      <p className="mt-1.5 text-[13px] leading-relaxed text-[var(--text-2)]">
        Your text is put beside the pages engines cited most for a question in the last 28 days, and
        each engine is asked the question {overview.trials_per_arm} times with those pages in front
        of it. You see how often it cited yours.
      </p>
      <p className="mt-1.5 text-xs leading-relaxed text-[var(--text-3)]">{overview.caveat}</p>

      {!overview.available ? (
        <p className="mt-3 text-[13px] text-[var(--text-2)]">{overview.reason}</p>
      ) : (
        <form action={action} className="mt-3 flex flex-col gap-3">
          <div className="grid gap-3 sm:grid-cols-2">
            <label className="flex flex-col gap-1 text-xs text-[var(--text-3)]">
              Text to test
              <select
                name="source"
                value={source}
                onChange={(e) => setSource(e.target.value)}
                className="field px-2 py-1.5 text-[13px]"
              >
                {drafts.map((d) => (
                  <option key={d.id} value={`draft:${d.id}`}>
                    Draft: {d.title || `#${d.id}`}
                  </option>
                ))}
                <option value={PASTE}>Paste text</option>
              </select>
            </label>
            <label className="flex flex-col gap-1 text-xs text-[var(--text-3)]">
              The question it answers
              <select name="query_id" className="field px-2 py-1.5 text-[13px]" defaultValue={overview.questions[0]?.id}>
                {overview.questions.map((q) => (
                  <option key={q.id} value={q.id}>
                    {q.text}
                  </option>
                ))}
              </select>
            </label>
          </div>
          {source === PASTE && (
            <label className="flex flex-col gap-1 text-xs text-[var(--text-3)]">
              Your text (up to {overview.max_chars.toLocaleString()} characters; the first{" "}
              {overview.doc_chars.toLocaleString()} are tested, the same length as every other page)
              <textarea
                name="text"
                rows={8}
                maxLength={overview.max_chars}
                className="field px-2 py-1.5 text-[13px]"
              />
            </label>
          )}
          <label className="flex flex-col gap-1 text-xs text-[var(--text-3)]">
            Your current page for this question (optional; tested the same way, for comparison)
            <input
              name="current_url"
              type="url"
              placeholder={
                overview.own_domains[0] ? `https://${overview.own_domains[0]}/…` : "https://…"
              }
              className="field px-2 py-1.5 text-[13px]"
            />
          </label>
          <div className="flex flex-wrap items-center gap-3">
            <button type="submit" disabled={pending} className="btn btn-primary px-3 py-1.5 text-[13px]">
              {pending ? "Starting…" : "Start the test"}
            </button>
            <span className="text-xs text-[var(--text-3)]">
              Runs on {overview.engines.join(", ")}. Up to {overview.per_hour} tests an hour,{" "}
              {overview.per_day} a day.
            </span>
          </div>
          {state && !state.ok && <p className="text-[13px] text-[var(--neg)]">{state.message}</p>}
        </form>
      )}

      {tests.length > 0 && (
        <div className="mt-4 border-t border-[var(--border)] pt-3">
          <h3 className="text-xs font-semibold uppercase tracking-wide text-[var(--text-3)]">
            Past tests
          </h3>
          <ul className="mt-2 flex flex-col gap-2">
            {tests.map((t) => {
              const open = openId === t.id;
              const overall = hasSummary(t.summary) ? t.summary.overall.draft : undefined;
              return (
                <li key={t.id} className="rounded-md border border-[var(--border)] p-3">
                  <div className="flex flex-wrap items-center justify-between gap-2">
                    <div className="min-w-0">
                      <p className="text-[13px] font-medium text-[var(--text)]">{t.question}</p>
                      <p className="text-xs text-[var(--text-3)]">
                        {fmtDate(t.created_at.slice(0, 10))} · {STATUS_LABEL[t.status]}
                        {t.status === "done" && overall && ` · cited in ${outOf(overall)}`}
                        {t.draft_id !== null && ` · draft #${t.draft_id}`}
                      </p>
                    </div>
                    <button
                      type="button"
                      onClick={() => setOpenId(open ? null : t.id)}
                      aria-expanded={open}
                      className="btn btn-ghost px-2.5 py-1 text-[12px]"
                    >
                      {open ? "Close" : "Open"}
                    </button>
                  </div>
                  {open && <Result test={t} />}
                </li>
              );
            })}
          </ul>
        </div>
      )}
    </section>
  );
}
