import { apiFetch, rangeQuery, type CitationsPayload, type Me } from "@/lib/api";
import { DashNav } from "@/components/dash-nav";
import { NoOrgNotice } from "@/components/no-org-notice";
import { ScreenLead } from "@/components/screen-lead";
import { AIOTile } from "@/components/aio-tile";
import { surfaceLabel } from "@/lib/viz";
import { EngineMark, ExtLink } from "@/components/ui";
import { AddToPlan } from "@/components/plan-buttons";

/** A row of engine marks, each with the engine name on hover. */
function Marks({ surfaces }: { surfaces: string[] }) {
  return (
    <span className="flex flex-wrap gap-1">
      {surfaces.map((c) => (
        <span key={c} title={surfaceLabel(c)}>
          <EngineMark surface={c} size={16} />
        </span>
      ))}
    </span>
  );
}

const CATEGORY_STYLES: Record<string, string> = {
  brand: "bg-[var(--accent)] text-[var(--accent-ink)]",
  competitor: "bg-[var(--ink)] text-[var(--ink-text)]",
  other: "bg-[var(--surface-2)] text-[var(--text)]",
};

export default async function CitationsPage({
  searchParams,
}: {
  searchParams: Promise<{ from?: string; to?: string }>;
}) {
  const { from, to } = await searchParams;
  const [me, payload] = await Promise.all([
    apiFetch<Me>("/api/me"),
    apiFetch<CitationsPayload>(`/api/tenant/citations-intel${rangeQuery(from, to)}`),
  ]);
  if (payload.status === 403) {
    return (
      <NoOrgNotice active="Citations" isSuperadmin={me.data?.is_superadmin} detail={payload.error} />
    );
  }
  const data = payload.data;

  // The lead: whose sites the answers lean on, and which third-party page to
  // go after first (one that names a rival and not you reaches every answer
  // that cites it).
  const cites = (cat: string) =>
    (data?.domains ?? []).filter((d) => d.category === cat).reduce((a, d) => a + d.count, 0);
  const totalCites = (data?.domains ?? []).reduce((a, d) => a + d.count, 0);
  const yours = cites("brand");
  const rivals = cites("competitor");
  const thirdParty = (data?.power_pages ?? []).filter((p) => p.category === "other");
  const checked = thirdParty.filter((p) => p.on_page !== null);
  const absent = checked.filter((p) => p.on_page === false);
  const pitch = absent.find((p) => p.competitors_on_page.length > 0) ?? absent[0];
  const consulted = data?.consulted_domains ?? [];
  const lead =
    !data || data.domains.length === 0
      ? {
          tells: "No citations captured yet.",
          act: "Nothing to do yet.",
          tone: "neutral" as const,
        }
      : {
          tells:
            checked.length > 0
              ? `You're named on ${checked.length - absent.length} of the ${checked.length} pages engines lean on most.`
              : `Your site gets ${yours} of ${totalCites} citations; rivals' sites get ${rivals}.`,
          act: pitch
            ? pitch.competitors_on_page.length > 0
              ? `See what is realistic on ${pitch.domain}; it names ${pitch.competitors_on_page[0]}, not you.`
              : `See what is realistic on ${pitch.domain}; it names nobody yet.`
            : consulted.length > 0
              ? `See what is realistic on ${consulted[0].domain}; engines already read it.`
              : "Hold what's winning.",
          href: pitch || consulted.length > 0 ? "/dashboard/action-plan" : undefined,
          hrefLabel: "Action Plan",
          tone: (yours === 0 && totalCites > 0
            ? "bad"
            : !pitch && yours > 0
              ? "good"
              : "neutral") as "good" | "bad" | "neutral",
        };

  return (
    <main className="mx-auto max-w-[1400px] px-6 pb-16">
      <DashNav active="Citations" isSuperadmin={me.data?.is_superadmin} withDateRange />
      <ScreenLead screen="citations" {...lead} />

      {!data ? (
        <p className="text-sm text-[var(--text-2)]">{payload.error}</p>
      ) : (
        <>
          <div className="mb-6 grid gap-4 sm:grid-cols-2">
            <AIOTile aio={data.aio} bare={false} />
            <div className="card p-4">
              <div className="text-3xl font-semibold tabular-nums">
                {data.domains.filter((d) => d.category === "brand").length > 0 ? "Yes" : "No"}
              </div>
              <div className="mt-1 text-sm text-[var(--text-2)]">
                Your site cited
              </div>
            </div>
          </div>

          {(data.power_pages ?? []).length > 0 && (
            <section className="card mb-6 p-4">
              <h2 className="mb-4 text-sm font-medium text-[var(--text-2)]">
                Most-cited pages in your category
              </h2>
              <div className="overflow-x-auto">
                <table className="w-full text-left text-sm min-w-[640px]">
                  <thead className="text-[var(--text-2)]">
                    <tr>
                      <th className="py-2 pr-4">Page</th>
                      <th className="pr-4">Owner</th>
                      <th className="pr-4">Names you</th>
                      <th className="pr-4 text-right">Questions</th>
                      <th className="pr-4 text-right">Citations</th>
                      <th className="pr-4">Engines</th>
                      <th></th>
                    </tr>
                  </thead>
                  <tbody>
                    {data.power_pages.slice(0, 15).map((p) => (
                      <tr key={p.url} className="border-t border-[var(--border)]">
                        <td className="max-w-md py-2.5 pr-4">
                          <span className="block truncate text-[13px] font-medium" title={p.url}>
                            <ExtLink href={p.url} />
                          </span>
                        </td>
                        <td className="pr-4">
                          <span
                            className={`rounded px-2 py-0.5 text-xs font-medium ${
                              CATEGORY_STYLES[p.category] ?? CATEGORY_STYLES.other
                            }`}
                          >
                            {p.category === "brand"
                              ? "yours"
                              : p.category === "competitor"
                                ? "rival"
                                : "third party"}
                          </span>
                        </td>
                        <td className="pr-4 text-xs">
                          {p.category !== "other" ? (
                            <span className="text-[var(--text-3)]">—</span>
                          ) : p.on_page === null ? (
                            <span className="text-[var(--text-3)]" title="Not crawled yet">
                              not crawled
                            </span>
                          ) : p.on_page ? (
                            <span
                              className="font-medium text-[var(--pos)]"
                              title={
                                p.competitors_on_page.length
                                  ? `Also names: ${p.competitors_on_page.join(", ")}`
                                  : "You're named; no rivals detected"
                              }
                            >
                              ✓ named
                            </span>
                          ) : (
                            <span
                              className="font-medium text-[var(--neg)]"
                              title={
                                p.competitors_on_page.length
                                  ? `Names ${p.competitors_on_page.join(", ")} but not you. Worth pitching.`
                                  : "Neither you nor tracked rivals are named"
                              }
                            >
                              ✗ absent
                            </span>
                          )}
                        </td>
                        <td className="pr-4 text-right tabular-nums">{p.queries}</td>
                        <td className="pr-4 text-right font-semibold tabular-nums">{p.citations}</td>
                        <td className="pr-4">
                          <Marks surfaces={p.surfaces} />
                        </td>
                        <td>
                          {p.category === "other" && p.on_page === false && (
                            <AddToPlan
                              gapRef={`cite:${p.domain}`}
                              title={`Get named on ${p.domain}`}
                              actionText={
                                p.competitors_on_page.length
                                  ? `Pitch ${p.url}; it names ${p.competitors_on_page.join(", ")}, not you.`
                                  : `Pitch ${p.url}; it names nobody yet.`
                              }
                              link="/dashboard/citations"
                            />
                          )}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </section>
          )}

          {Object.keys(data.source_types_by_engine ?? {}).length > 0 && (
            <section className="card mb-6 p-4">
              <h2 className="mb-4 text-sm font-medium text-[var(--text-2)]">
                Source types cited, by engine
              </h2>
              <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
                {Object.entries(data.source_types_by_engine).map(([surface, types]) => {
                  const total = Object.values(types).reduce((a, b) => a + b, 0) || 1;
                  return (
                    <div key={surface} className="card-inset p-3">
                      <div className="mb-2 flex items-center gap-2 text-sm font-medium">
                        <EngineMark surface={surface} size={16} />
                        {surfaceLabel(surface)}
                      </div>
                      <div className="space-y-1">
                        {Object.entries(types).map(([type, count]) => (
                          <div key={type} className="flex items-center justify-between text-xs">
                            <span className="text-[var(--text-2)]">{type}</span>
                            <span className="tabular-nums text-[var(--text-3)]">
                              {Math.round((100 * count) / total)}%
                            </span>
                          </div>
                        ))}
                      </div>
                    </div>
                  );
                })}
              </div>
            </section>
          )}

          {(data.consulted_domains ?? []).length > 0 && (
            <section className="card mb-6 p-4">
              <h2 className="mb-4 text-sm font-medium text-[var(--text-2)]">
                Read by engines, never cited
              </h2>
              <div className="flex flex-wrap gap-2">
                {data.consulted_domains.slice(0, 20).map((d) => (
                  <span key={d.domain} className="chip" title={`${d.queries} questions`}>
                    <ExtLink href={`https://${d.domain}`}>{d.domain}</ExtLink>
                    <span className="ml-1.5 text-[var(--text-3)]">·{d.count}</span>
                  </span>
                ))}
              </div>
            </section>
          )}

          <section className="card p-4">
            <h2 className="mb-4 text-sm font-medium text-[var(--text-2)]">
              Every domain cited, all engines
            </h2>
            {data.domains.length === 0 ? (
              <p className="text-sm text-[var(--text-3)]">No citations captured yet.</p>
            ) : (
              <div className="overflow-x-auto"><table className="w-full text-left text-sm min-w-[640px]">
                <thead className="text-[var(--text-2)]">
                  <tr>
                    <th className="py-2 pr-4">Domain</th>
                    <th className="pr-4">Owner</th>
                    <th className="pr-4 text-right">Citations</th>
                    <th>Engines</th>
                  </tr>
                </thead>
                <tbody>
                  {data.domains.map((d) => (
                    <tr key={d.domain} className="border-t border-[var(--border)]">
                      <td className="py-2.5 pr-4 font-medium">
                        <ExtLink href={`https://${d.domain}`}>{d.domain}</ExtLink>
                      </td>
                      <td className="pr-4">
                        <span
                          className={`rounded px-2 py-0.5 text-xs font-medium ${
                            CATEGORY_STYLES[d.category] ?? CATEGORY_STYLES.other
                          }`}
                        >
                          {d.category || "other"}
                        </span>
                      </td>
                      <td className="pr-4 text-right font-semibold tabular-nums">{d.count}</td>
                      <td>
                        <Marks surfaces={d.surfaces} />
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table></div>
            )}
          </section>
        </>
      )}
    </main>
  );
}
