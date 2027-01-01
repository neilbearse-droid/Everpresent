import type { ReaderShare, ReaderSummary, ReaderTally } from "@/lib/api";

/** "4" or "2.5": a median of whole positions is whole or a half. */
function position(value: number | null): string {
  if (value === null) return "–";
  return Number.isInteger(value) ? String(value) : value.toFixed(1);
}

function Share({ label, share, tone }: { label: string; share: ReaderShare; tone?: string }) {
  return (
    <div>
      <div className={`text-3xl font-semibold tabular-nums ${tone ?? ""}`}>{share.rate}%</div>
      <div className="text-xs tabular-nums text-[var(--text-3)]">
        {share.low}–{share.high}%
      </div>
      <div className="mt-1 text-sm text-[var(--text-2)]">{label}</div>
    </div>
  );
}

function Row({ name, t, own }: { name: string; t: ReaderTally; own?: boolean }) {
  return (
    <tr className="border-t border-[var(--border)]">
      <td className={`py-1.5 pr-4 ${own ? "font-medium" : ""}`}>{name}</td>
      <td className="py-1.5 pr-4 tabular-nums">{t.recommended.rate}%</td>
      <td className="py-1.5 pr-4 tabular-nums">{t.named_not_recommended.rate}%</td>
      <td className="py-1.5 pr-4 tabular-nums">{t.warned.rate}%</td>
      <td className="py-1.5 tabular-nums">{position(t.median_position)}</td>
    </tr>
  );
}

/** How the answers present the brand, as read by a model: an addition to the
 * measured mention rate above it, never a replacement. Renders one quiet
 * line when there is nothing to show yet. */
export function ReaderPanel({ r }: { r: ReaderSummary | null }) {
  if (!r) return null;
  if (!r.observed || !r.brand) {
    return (
      <p className="mb-6 text-xs text-[var(--text-3)]">
        {r.reader_on
          ? `How you are named (recommended, listed or warned against) appears once ${r.min_answers} answers have been read. ${r.coverage.read} read so far.`
          : "How you are named (recommended, listed or warned against) needs the answer reader, which is switched on for your account by our team."}
      </p>
    );
  }
  const b = r.brand;
  const competitors = r.competitors ?? [];
  return (
    <section className="card mb-6 p-4">
      <div className="flex flex-wrap items-start justify-between gap-10">
        <div>
          <h2 className="mb-3 text-sm font-medium text-[var(--text-2)]">How you are named</h2>
          <div className="flex flex-wrap gap-8">
            <Share label="Recommended" share={b.recommended} tone="text-[var(--pos)]" />
            <Share label="Named, not recommended" share={b.named_not_recommended} />
            <Share
              label="Warned against"
              share={b.warned}
              tone={b.warned.mentioned > 0 ? "text-[var(--neg)]" : undefined}
            />
            <div>
              <div className="text-3xl font-semibold tabular-nums">
                {position(b.median_position)}
              </div>
              <div className="text-xs text-[var(--text-3)]">median</div>
              <div className="mt-1 text-sm text-[var(--text-2)]">Position in the list</div>
            </div>
          </div>
          <p className="mt-3 max-w-xl text-[11px] text-[var(--text-3)]">
            Shares of the {r.coverage.read} answers read, out of {r.coverage.answers} in this
            period ({r.coverage.rate}% read), {r.window.start} to {r.window.end}. Position counts
            every option the answer presents, including brands you don&apos;t track
            {b.positioned_answers > 0 ? ` (${b.positioned_answers} answers placed you in a list)` : ""}.
          </p>
          <p className="mt-2 max-w-xl text-[11px] text-[var(--text-3)]">{r.method}</p>
        </div>
        {competitors.length > 0 && (
          <div className="min-w-72 flex-1 overflow-x-auto">
            <p className="bp-label mb-2">Against your competitors</p>
            <table className="w-full text-left text-sm">
              <thead>
                <tr className="text-xs text-[var(--text-3)]">
                  <th className="pb-2 pr-4 font-medium">Brand</th>
                  <th className="pb-2 pr-4 font-medium">Recommended</th>
                  <th className="pb-2 pr-4 font-medium">Named only</th>
                  <th className="pb-2 pr-4 font-medium">Warned against</th>
                  <th className="pb-2 font-medium">Position</th>
                </tr>
              </thead>
              <tbody>
                <Row name={r.brand_name} t={b} own />
                {competitors.map((c) => (
                  <Row key={c.name} name={c.name} t={c} />
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>
    </section>
  );
}
