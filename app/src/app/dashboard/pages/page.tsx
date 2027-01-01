import {
  apiFetch,
  type FirstPartySummary,
  type Me,
  type OwnPages,
  type SiteSearches,
} from "@/lib/api";
import { DashNav } from "@/components/dash-nav";
import { NoOrgNotice } from "@/components/no-org-notice";
import { ScreenLead } from "@/components/screen-lead";
import { ImportFirstParty } from "./import-form";
import { fmtDate } from "@/lib/viz";
import { AddToPlan } from "@/components/plan-buttons";
import { EngineMark } from "@/components/ui";

const BAD_FLAGS = new Set(["facts conflict", "noindex", "unreachable", "errors for AI bots", "not in Brave"]);
const FP_LABEL: Record<string, string> = {
  "gsc:impressions": "Google AI impressions",
  "gsc:clicks": "Google AI clicks",
  "bing:clicks": "Bing AI clicks",
  "bing:citations": "Bing/Copilot citations",
  "cloudflare:requests": "Cloudflare AI requests",
  "ga4:sessions": "AI referral sessions",
};

function fpText(fp: Record<string, number>) {
  const entries = Object.entries(fp);
  if (!entries.length) return "—";
  return entries
    .slice(0, 3)
    .map(([k, v]) => `${FP_LABEL[k] ?? k.replace(":", " ")}: ${Math.round(v).toLocaleString()}`)
    .join(" · ");
}

/** Which sites the engines searched inside while answering: yours vs rivals'. */
function SiteSearchesPanel({ s }: { s: SiteSearches }) {
  const top = s.targets[0]?.count || 1;
  return (
    <section className="blueprint mb-6 grid-cols-1 lg:grid-cols-2">
      <div>
        <div className="bp-bar">
          <span>Sites the engines search inside</span>
          <span>last {s.days} days</span>
        </div>
        <div className="p-4">
          {s.site_searches === 0 ? (
            <p className="text-sm text-[var(--text-2)]">No site searches yet.</p>
          ) : (
            <>
              <ul className="space-y-2">
                {s.targets.map((t) => (
                  <li key={`${t.kind}:${t.name}`} className="text-sm">
                    <div className="flex items-center gap-3">
                      <span
                        className={`w-36 shrink-0 truncate ${t.kind === "owned" ? "font-semibold" : ""}`}
                        title={t.domains.join(", ")}
                      >
                        {t.kind === "owned" ? `${t.name} (you)` : t.name}
                      </span>
                      <span className="h-2 flex-1 rounded-r bg-[var(--surface-2)]">
                        <span
                          className="block h-2 rounded-r"
                          style={{
                            width: `${Math.max(3, (100 * t.count) / top)}%`,
                            background:
                              t.kind === "owned"
                                ? "var(--accent)"
                                : t.kind === "competitor"
                                  ? "var(--border-strong)"
                                  : "var(--border)",
                          }}
                        />
                      </span>
                      <span className="w-10 text-right tabular-nums">{t.count}</span>
                    </div>
                    {t.kind === "competitor" && t.top_asks.length > 0 && (
                      <p className="ml-[9.75rem] mt-0.5 text-xs text-[var(--text-3)]">
                        Looked for: {t.top_asks.map((a) => `“${a}”`).join(", ")}
                      </p>
                    )}
                  </li>
                ))}
              </ul>
              {!s.has_domains && (
                <p className="mt-3 text-xs text-[var(--text-3)]">Your domains aren&apos;t set up yet.</p>
              )}
            </>
          )}
        </div>
      </div>
      <div>
        <div className="bp-bar">
          <span>Searched for on your site</span>
          <span>times · engines</span>
        </div>
        {s.looked_for.length === 0 ? (
          <p className="p-4 text-sm text-[var(--text-2)]">
            {s.owned === 0
              ? "No searches inside your site yet."
              : "No search terms recorded."}
          </p>
        ) : (
          <ul className="divide-y divide-[var(--line)]">
            {s.looked_for.map((l) => (
              <li key={l.text} className="flex items-center justify-between gap-3 px-4 py-2 text-sm">
                <span>“{l.text}”</span>
                <span className="shrink-0 text-xs text-[var(--text-3)]">
                  {l.count}× · {l.engines.join(", ")}
                </span>
              </li>
            ))}
          </ul>
        )}
      </div>
    </section>
  );
}

export default async function YourPagesPage() {
  const [me, res, fp, ss] = await Promise.all([
    apiFetch<Me>("/api/me"),
    apiFetch<OwnPages>("/api/tenant/own-pages?days=30"),
    apiFetch<FirstPartySummary>("/api/tenant/first-party"),
    apiFetch<SiteSearches>("/api/tenant/site-searches?days=30"),
  ]);
  if (res.status === 403) {
    return <NoOrgNotice active="Your Pages" isSuperadmin={me.data?.is_superadmin} detail={res.error} />;
  }
  const d = res.data;
  const sources = fp.data?.sources ?? [];
  const nSources = new Set(sources.map((s) => s.source)).size;

  // The lead: how many of your own pages the answers use, how many have a
  // problem, and which one to fix first (the table is already worst first).
  const pages = d?.pages ?? [];
  const worst = pages.find((p) => p.flags.length > 0);
  const conflicts = pages.filter((p) => p.fact_conflicts.length > 0).length;
  const erroring = pages.filter((p) => p.crawl && p.crawl.status !== "ok").length;
  const lead = !d
    ? {
        tells: "Your pages couldn't be loaded right now.",
        act: "Try again in a moment.",
        tone: "neutral" as const,
      }
    : d.pages_total === 0
      ? {
          tells: `No AI answer linked one of your pages in ${d.days} days.`,
          act: "See Recommendations for how to get cited.",
          href: "/dashboard/recommendations",
          hrefLabel: "Recommendations",
          tone: "neutral" as const,
        }
      : {
          tells:
            d.flagged === 0
              ? `AI answers used ${d.pages_total} of your pages; none has a problem.`
              : `${d.flagged} of the ${d.pages_total} pages AI answers use need attention.`,
          act: worst
            ? worst.fact_conflicts.length > 0
              ? `Fix ${worst.path}; it contradicts your fact sheet.`
              : worst.flags.includes("noindex")
                ? `Remove noindex from ${worst.path}; no search engine can retrieve it.`
                : worst.crawl && worst.crawl.status !== "ok"
                  ? `Fix ${worst.path}; it errors for AI bots.`
                  : worst.flags.includes("not in Brave")
                    ? `Brave didn't return ${worst.path} when searched for its own URL. Check it can be indexed.`
                    : `Date and refresh ${worst.path}.`
            : "Keep cited pages dated and current.",
          tone: (d.flagged === 0 ? "good" : conflicts > 0 || erroring > 0 ? "bad" : "neutral") as
            | "good"
            | "bad"
            | "neutral",
        };

  return (
    <main className="mx-auto max-w-[1400px] px-6 pb-16">
      <DashNav active="Your Pages" isSuperadmin={me.data?.is_superadmin} />
      <ScreenLead screen="pages" {...lead} />

      {!d ? (
        <p className="text-sm text-[var(--text-2)]">{res.error}</p>
      ) : (
        <>
          <section className="blueprint mb-6 grid-cols-2 md:grid-cols-4">
            {[
              ["Own pages AI uses", d.pages_total.toLocaleString(), `last ${d.days} days`],
              ["Need attention", d.flagged.toLocaleString(), "conflicts, errors, stale"],
              ["Bot logs", d.has_logs ? "Connected" : "Not yet", "AI bots on your site"],
              ["First-party data", nSources ? `${nSources} source${nSources === 1 ? "" : "s"}` : "None yet", "Google · Bing · Cloudflare · GA4"],
            ].map(([label, value, sub]) => (
              <div key={label} className="p-4">
                <div className="bp-label">{label}</div>
                <div className="bp-metric mt-1 text-[26px]">{value}</div>
                <div className="mt-1 text-xs text-[var(--text-3)]">{sub}</div>
              </div>
            ))}
          </section>

          <section className="blueprint mb-6 grid-cols-1">
            <div>
              <div className="bp-bar">
                <span>Your pages in AI answers</span>
                <span>Worst first</span>
              </div>
              {d.pages.length === 0 ? (
                <p className="p-4 text-sm text-[var(--text-2)]">
                  No answers linked your pages in the last {d.days} days.
                </p>
              ) : (
                <div className="overflow-x-auto">
                  <table className="bp-table w-full min-w-[880px]">
                    <thead>
                      <tr>
                        <th>Page</th>
                        <th className="text-right">Cited</th>
                        <th>Status</th>
                        <th>Checked</th>
                        <th>Freshness</th>
                        <th>Facts</th>
                        {d.has_brave && <th>Brave</th>}
                        {d.has_logs && <th className="text-right">AI bot reads</th>}
                        {d.has_first_party && <th>Google / Bing</th>}
                        <th></th>
                      </tr>
                    </thead>
                    <tbody>
                      {d.pages.map((p) => (
                        <tr key={p.path} className="align-top">
                          <td className="max-w-[300px]">
                            <div className="font-mono text-[12.5px] font-semibold [overflow-wrap:anywhere]">
                              {/* Break lines after / and -, never mid-word. */}
                              {p.path.replace(/([/-])/g, "$1\u200b")}
                            </div>
                            <div className="mt-1 flex items-center gap-1">
                              {p.engines.length === 0 ? (
                                <span className="text-xs text-[var(--text-3)]">not cited lately</span>
                              ) : (
                                p.engines.map((e) => (
                                  <span key={e} title={e}>
                                    <EngineMark surface={e} size={16} />
                                  </span>
                                ))
                              )}
                            </div>
                          </td>
                          <td className="text-right font-semibold tabular-nums">
                            {p.cited}
                            {p.inline > 0 && <div className="text-xs font-normal text-[var(--text-3)]">{p.inline} in text</div>}
                          </td>
                          <td>
                            <div className="flex flex-col items-start gap-1">
                              {p.flags.length === 0 ? (
                                <span className="bp-mark text-xs">No issues</span>
                              ) : (
                                p.flags.map((f) =>
                                  BAD_FLAGS.has(f) ? (
                                    <span key={f} className="bp-neg whitespace-nowrap text-xs">{f}</span>
                                  ) : (
                                    <span key={f} className="chip">{f}</span>
                                  ),
                                )
                              )}
                            </div>
                          </td>
                          <td className="whitespace-nowrap text-[12.5px]">
                            {p.crawl ? (
                              p.crawl.status === "ok" ? (
                                <>
                                  <span className="text-[var(--text-3)]">✓</span> {fmtDate(p.crawl.checked)}
                                </>
                              ) : (
                                <span className="bp-neg">Error {p.crawl.http_status ?? ""}</span>
                              )
                            ) : (
                              <span className="text-[var(--text-3)]">Not yet</span>
                            )}
                          </td>
                          <td className="whitespace-nowrap text-[12.5px]">
                            {!p.crawl ? (
                              <span className="text-[var(--text-3)]">—</span>
                            ) : p.crawl.has_updated_date ? (
                              <span className="text-[var(--text-2)]">Updated date shown</span>
                            ) : p.crawl.latest_year ? (
                              <span className="text-[var(--text-2)]">Newest year {p.crawl.latest_year}</span>
                            ) : (
                              <span className="chip">No date</span>
                            )}
                          </td>
                          <td className="max-w-[260px] text-[12.5px]">
                            {p.fact_conflicts.length === 0 ? (
                              <span className="text-[var(--text-3)]">{p.crawl ? "✓" : "—"}</span>
                            ) : (
                              p.fact_conflicts.slice(0, 2).map((c, i) => (
                                <div key={i} className="mb-2 last:mb-0">
                                  <div>
                                    <span className="bp-neg text-[11px]">Says</span>{" "}
                                    <b>&ldquo;{c.stated}&rdquo;</b>
                                  </div>
                                  <div className="text-xs text-[var(--text-2)]">
                                    Fact sheet:{" "}
                                    {c.label ||
                                      (c.kind === "disallowed"
                                        ? `never say “${c.expected}”`
                                        : `${c.subject} is ${c.expected}`)}
                                  </div>
                                </div>
                              ))
                            )}
                          </td>
                          {d.has_brave && (
                            <td className="whitespace-nowrap text-[12.5px]">
                              {p.crawl?.brave_indexed === true ? (
                                <span className="text-[var(--text-3)]">✓ indexed</span>
                              ) : p.crawl?.brave_indexed === false ? (
                                <span className="bp-neg">not indexed</span>
                              ) : (
                                <span className="text-[var(--text-3)]">—</span>
                              )}
                            </td>
                          )}
                          {d.has_logs && (
                            <td className="text-right tabular-nums text-[12.5px]">
                              {p.bot_reads.toLocaleString()}
                              {p.bot_errors > 0 && (
                                <div className="text-xs text-[var(--text-3)]">{p.bot_errors} errors</div>
                              )}
                            </td>
                          )}
                          {d.has_first_party && (
                            <td className="max-w-[220px] text-[12px] text-[var(--text-2)]">{fpText(p.first_party)}</td>
                          )}
                          <td className="whitespace-nowrap text-right">
                            {p.flags.length > 0 && (
                              <AddToPlan
                                gapRef={`page:${p.path}`}
                                title={
                                  p.fact_conflicts.length > 0
                                    ? `Fix facts on ${p.path}`
                                    : p.flags.includes("noindex")
                                      ? `Remove noindex from ${p.path}`
                                      : p.crawl && p.crawl.status !== "ok"
                                        ? `Fix errors on ${p.path}`
                                        : p.flags.includes("not in Brave")
                                          ? `Check ${p.path} can be indexed: Brave didn't return it`
                                          : `Date and refresh ${p.path}`
                                }
                                actionText={
                                  p.fact_conflicts.length > 0
                                    ? `Page says “${p.fact_conflicts[0].stated}”; fact sheet: ${
                                        p.fact_conflicts[0].label ||
                                        `${p.fact_conflicts[0].subject} is ${p.fact_conflicts[0].expected}`
                                      }.`
                                    : p.flags.join(", ")
                                }
                                link="/dashboard/pages"
                              />
                            )}
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </div>
          </section>

          {ss.data && <SiteSearchesPanel s={ss.data} />}

          <section className="blueprint mb-6 grid-cols-1 lg:grid-cols-2">
            <div>
              <div className="bp-bar">
                <span>First-party AI data</span>
                <span>Google · Bing · Cloudflare · GA4</span>
              </div>
              <div className="p-4">
                <ImportFirstParty sources={fp.data?.available ?? { gsc: "Google Search Console" }} />
              </div>
              {sources.length > 0 && (
                <div className="overflow-x-auto">
                  <table className="bp-table w-full min-w-[460px]">
                    <thead>
                      <tr>
                        <th>Source</th>
                        <th>Metric</th>
                        <th className="text-right">Total</th>
                        <th>Dates</th>
                      </tr>
                    </thead>
                    <tbody>
                      {sources.map((s) => (
                        <tr key={`${s.source}-${s.metric}`}>
                          <td>{s.label}</td>
                          <td>{s.metric.replaceAll("_", " ")}</td>
                          <td className="text-right tabular-nums">{s.total.toLocaleString()}</td>
                          <td className="whitespace-nowrap text-xs text-[var(--text-3)]">
                            {s.from ? `${s.from} → ${s.to}` : "no dates"}
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </div>
            <div>
              <div className="bp-bar">
                <span>In AI features, not in our samples</span>
                <span>{d.in_ai_features_not_sampled.length}</span>
              </div>
              {d.in_ai_features_not_sampled.length === 0 ? (
                <p className="p-4 text-sm text-[var(--text-2)]">
                  {d.has_first_party ? "None." : "Import Search Console or Bing data first."}
                </p>
              ) : (
                <>
                  <ul>
                    {d.in_ai_features_not_sampled.map((u) => (
                      <li key={u.path} className="border-t border-[var(--line)] px-4 py-2.5 text-[13px] first:border-t-0">
                        <div className="break-all font-mono text-[12.5px] font-medium">{u.path}</div>
                        <div className="text-xs text-[var(--text-3)]">{fpText(u.first_party)}</div>
                      </li>
                    ))}
                  </ul>
                </>
              )}
            </div>
          </section>
        </>
      )}
    </main>
  );
}
