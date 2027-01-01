import { apiFetch, type CalibrationPayload } from "@/lib/api";

/** The calibration view: for each kind of fix, what the odds table said
 * against what was measured, and what the ranking uses now. Counted across
 * every client; the "this client" column is the one being viewed. */
export async function LearningPanel({ slug }: { slug: string }) {
  const res = await apiFetch<CalibrationPayload>(
    `/api/admin/learning?slug=${encodeURIComponent(slug)}`,
  );
  const data = res.data;
  return (
    <section className="card p-5 lg:col-span-2">
      <h2 className="mb-1 font-medium">What the ranking has learned</h2>
      <p className="mb-3 max-w-[80ch] text-xs text-[var(--text-2)]">
        Each kind of fix, across every client: the odds the table gave the fixes that were
        measured, how many reached a 28-day verdict against a tested control, and how many of
        those were proven.{" "}
        {data && (
          <>
            The table counts as {data.prior_strength} outcomes. Below {data.min_trials} outcomes
            the table&apos;s odds are used unchanged; above, the score is multiplied by the
            factor, never more than {data.max_step}x either way. Outcomes measured before{" "}
            {data.since} and the demo client are not used.
          </>
        )}
      </p>
      {!data ? (
        <p className="text-sm text-[var(--text-3)]">
          The track record could not be read{res.error ? `: ${res.error}` : "."}
        </p>
      ) : data.kinds.length === 0 ? (
        <p className="text-sm text-[var(--text-3)]">
          No fix has a final outcome yet. Every recommendation is ranked on the table&apos;s odds.
        </p>
      ) : (
        <div className="overflow-x-auto">
          <table className="w-full min-w-[640px] text-left text-[12.5px]">
            <thead className="text-[var(--text-3)]">
              <tr>
                <th className="py-1.5 pr-3 font-medium">Kind of fix</th>
                <th className="py-1.5 pr-3 font-medium">Table odds</th>
                <th className="py-1.5 pr-3 font-medium">Proven / measured</th>
                <th className="py-1.5 pr-3 font-medium">This client</th>
                <th className="py-1.5 pr-3 font-medium">Learned odds</th>
                <th className="py-1.5 pr-3 font-medium">Applied to ranking</th>
                <th className="py-1.5 font-medium">Left out</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-[var(--line)]">
              {data.kinds.map((k) => (
                <tr key={k.kind} className="align-top">
                  <td className="py-1.5 pr-3 font-mono">{k.kind}</td>
                  <td className="py-1.5 pr-3 tabular-nums">{k.prior ?? "—"}</td>
                  <td className="py-1.5 pr-3 tabular-nums">
                    {k.trials ? `${k.successes} of ${k.trials}` : "—"}
                    {k.trials > 0 && (
                      <span className="text-[var(--text-3)]">
                        {" "}
                        ({k.tenants} {k.tenants === 1 ? "client" : "clients"})
                      </span>
                    )}
                  </td>
                  <td className="py-1.5 pr-3 tabular-nums">
                    {k.own_trials ? `${k.own_successes} of ${k.own_trials}` : "—"}
                  </td>
                  <td className="py-1.5 pr-3 tabular-nums">{k.posterior ?? "—"}</td>
                  <td className="py-1.5 pr-3">{k.status}</td>
                  <td className="py-1.5 text-[var(--text-2)]">
                    {k.left_out_total === 0
                      ? "—"
                      : Object.entries(k.left_out).map(([reason, n]) => (
                          <div key={reason}>
                            {n}: {data.reasons[reason] ?? reason}
                          </div>
                        ))}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </section>
  );
}
