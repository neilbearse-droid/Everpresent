import Link from "next/link";
import type { ReactNode } from "react";
import { apiFetch, type AccessSettings, type AccountSettings, type Me } from "@/lib/api";
import { DashNav } from "@/components/dash-nav";
import { NoOrgNotice } from "@/components/no-org-notice";
import { AccessPanel } from "./access-panel";

function limit(n: number | null, unit: string): string {
  return n === null ? `No limit on ${unit}` : `Up to ${n} ${unit}`;
}

function fmtWhen(iso: string | null): string {
  if (!iso) return "";
  // The API returns UTC without a suffix.
  const d = new Date(/[zZ]|[+-]\d\d:\d\d$/.test(iso) ? iso : `${iso}Z`);
  if (Number.isNaN(d.getTime())) return "";
  return (
    d.toLocaleString("en-US", {
      weekday: "long",
      month: "short",
      day: "numeric",
      hour: "2-digit",
      minute: "2-digit",
      hour12: false,
      timeZone: "UTC",
    }) + " UTC"
  );
}

function Block({ title, children }: { title: string; children: ReactNode }) {
  return (
    <section className="card p-5">
      <h2 className="bp-label mb-3">{title}</h2>
      <div className="space-y-2 text-[14px] leading-relaxed text-[var(--text)]">{children}</div>
    </section>
  );
}

/**
 * What the account is on, read-only: the plan and its limits, the engines
 * measured, the schedule, who gets the emails and whether GA4 is connected.
 * It exists so a client can check these without asking. Nothing here shows
 * a price or what a run costs. Below it, the one part a client manages here:
 * Access (API tokens and alert webhooks).
 */
export default async function SettingsPage() {
  const [me, settings, access] = await Promise.all([
    apiFetch<Me>("/api/me"),
    apiFetch<AccountSettings>("/api/tenant/settings"),
    apiFetch<AccessSettings>("/api/tenant/access"),
  ]);
  if (settings.status === 403) {
    return <NoOrgNotice active="Settings" isSuperadmin={me.data?.is_superadmin} detail={settings.error} />;
  }
  const s = settings.data;

  return (
    <main className="mx-auto max-w-[1100px] px-6 pb-16">
      <DashNav active="Settings" isSuperadmin={me.data?.is_superadmin} />
      {!s ? (
        <p className="text-sm text-[var(--text-2)]">
          The settings could not be loaded. Try again shortly.
        </p>
      ) : (
        <>
          <div className="grid gap-4 md:grid-cols-2">
            <Block title="Plan">
              <p className="text-[19px] font-semibold tracking-[-0.015em]">{s.plan.name}</p>
              <ul className="list-disc space-y-1 pl-5 text-[13.5px] text-[var(--text-2)]">
                <li>
                  {limit(s.plan.limits.questions, "questions")} ({s.usage.questions_active} active
                  now)
                </li>
                <li>
                  {limit(s.plan.limits.personas, "personas")} ({s.usage.personas} set up)
                </li>
                <li>
                  {limit(s.plan.limits.engines, "engines")} ({s.engines.measured.length} measured)
                </li>
                <li>{limit(s.plan.limits.markets, s.plan.limits.markets === 1 ? "market" : "markets")}</li>
                <li>
                  {s.plan.limits.scheduled_runs_per_day === null
                    ? "No limit on scheduled runs per day"
                    : `Up to ${s.plan.limits.scheduled_runs_per_day} scheduled ${s.plan.limits.scheduled_runs_per_day === 1 ? "run" : "runs"} a day`}
                </li>
                <li>
                  Each question is asked {s.plan.limits.answers_per_question}{" "}
                  {s.plan.limits.answers_per_question === 1 ? "time" : "times"} per engine on each
                  run
                </li>
                <li>
                  Diagnosis (why you are missing, with content briefs):{" "}
                  {s.plan.includes.diagnosis ? "included" : "not included"}
                </li>
                <li>
                  Sub-search checks: {s.plan.includes.sub_search_checks ? "included" : "not included"}
                </li>
                <li>
                  Visits from AI (GA4): {s.plan.includes.visits_from_ai ? "included" : "not included"}
                </li>
              </ul>
            </Block>

            <Block title="Engines">
              {s.engines.measured.length === 0 ? (
                <p className="text-[var(--text-2)]">No engine is being measured yet.</p>
              ) : (
                <>
                  <p>Asked on every run:</p>
                  <ul className="flex flex-wrap gap-1.5">
                    {s.engines.measured.map((e) => (
                      <li key={e.code} className="chip">
                        {e.label}
                      </li>
                    ))}
                  </ul>
                </>
              )}
              {s.engines.imported.length > 0 && (
                <p className="text-[13.5px] text-[var(--text-2)]">
                  Measured from imported captures: {s.engines.imported.map((e) => e.label).join(", ")}.
                </p>
              )}
              {s.engines.not_measured.length > 0 && (
                <p className="text-[13.5px] text-[var(--text-2)]">
                  Switched on but not asked (awaiting approval, or beyond the plan&apos;s engine
                  limit): {s.engines.not_measured.map((e) => e.label).join(", ")}.
                </p>
              )}
              <p className="text-[13px]">
                <Link href="/dashboard/engines" className="bp-link">
                  See each engine&apos;s numbers
                </Link>
              </p>
            </Block>

            <Block title="Schedule">
              {!s.schedule.set ? (
                <p className="text-[var(--text-2)]">
                  No schedule is set. Runs start only when EverPresent starts one by hand.
                </p>
              ) : !s.schedule.enabled ? (
                <p className="text-[var(--text-2)]">The schedule is paused. {s.schedule.in_words}</p>
              ) : (
                <>
                  <p>{s.schedule.in_words}</p>
                  {fmtWhen(s.schedule.next_run_at) && (
                    <p className="text-[13.5px] text-[var(--text-2)]">
                      Next run: {fmtWhen(s.schedule.next_run_at)}.
                    </p>
                  )}
                </>
              )}
              <p className="text-[13px]">
                <Link href="/dashboard/runs" className="bp-link">
                  See past runs
                </Link>
              </p>
            </Block>

            <Block title="Report emails">
              {s.emails.length === 0 ? (
                <p className="text-[var(--text-2)]">
                  Nobody receives the email yet. The reports are on the Overview to download.
                </p>
              ) : (
                <>
                  <p>After each run, the summary and the report go to:</p>
                  <ul className="space-y-0.5 font-mono text-[13px] text-[var(--text-2)]">
                    {s.emails.map((e) => (
                      <li key={e}>{e}</li>
                    ))}
                  </ul>
                </>
              )}
            </Block>

            <Block title="Google Analytics (GA4)">
              <p>
                {s.ga4.connected
                  ? "Connected. Visits from AI answers appear under Visits from AI."
                  : s.plan.includes.visits_from_ai
                    ? "Not connected. Without it the product cannot show visits that came from AI answers."
                    : "Not connected, and not part of this plan."}
              </p>
              {s.ga4.connected && (
                <p className="text-[13px]">
                  <Link href="/dashboard/outcome" className="bp-link">
                    Visits from AI
                  </Link>
                </p>
              )}
            </Block>

            <Block title="What you can change yourself">
              <ul className="list-disc space-y-1 pl-5 text-[13.5px] text-[var(--text-2)]">
                <li>
                  <Link href="/dashboard/queries" className="bp-link">
                    Pause or resume a question, and choose its personas
                  </Link>
                </li>
                <li>
                  <Link href="/dashboard/brand#facts" className="bp-link">
                    The facts AI answers are checked against
                  </Link>
                </li>
                <li>
                  <Link href="/dashboard/drafts" className="bp-link">
                    Your saved drafts
                  </Link>
                </li>
                <li>
                  <a href="#access" className="bp-link">
                    API tokens and alert webhooks
                  </a>
                </li>
              </ul>
              <p className="text-[13.5px] text-[var(--text-2)]">
                The plan, the engines, the schedule, the email list and the GA4 connection are
                changed by EverPresent. Tell your contact what you want changed.
              </p>
            </Block>
          </div>
          {/* Tokens and webhooks. Left out when it can't be read, so the rest
              of the page still stands. */}
          {access.data && <AccessPanel access={access.data} />}
        </>
      )}
    </main>
  );
}
