import Link from "next/link";
import type { ReaderAgreement } from "@/lib/api";

/** How often the answer reader and the name-matching detector agree that the
 * brand is named, with the answers where they differ so someone can read
 * them. Agreement is a consistency check, not accuracy. */
export function ReaderAgreementPanel({ slug, a }: { slug: string; a: ReaderAgreement | null }) {
  if (!a) {
    return <p className="text-xs text-[var(--text-3)]">The agreement check could not be loaded.</p>;
  }
  if (a.answers_read === 0 || a.agreement_rate === null) {
    return (
      <p className="text-xs text-[var(--text-3)]">
        No answers have been read in this period ({a.window.start} to {a.window.end}). The reader
        runs when Claude features are on for this client, on each new run and on Reprocess
        history.
      </p>
    );
  }
  return (
    <div className="flex flex-col gap-3">
      <div className="flex flex-wrap items-baseline gap-3">
        <span className="text-3xl font-semibold tabular-nums">{a.agreement_rate}%</span>
        <span className="text-sm tabular-nums text-[var(--text-2)]">
          ({a.low}–{a.high}%)
        </span>
        <span className="text-xs text-[var(--text-3)]">
          agree on whether the brand is named · {a.answers_read} answers read ·{" "}
          {a.window.start} to {a.window.end} · {a.reader_version}
        </span>
      </div>
      <p className="text-xs text-[var(--text-2)]">
        Both named it: {a.both_named} · neither: {a.neither_named} · reader only:{" "}
        {a.reader_only} · detector only: {a.detector_only}
      </p>
      <p className="text-xs text-[var(--warn-t)]">{a.note}</p>
      {a.disagreements.length > 0 && (
        <div className="overflow-x-auto">
          <table className="w-full text-left text-xs">
            <thead>
              <tr className="text-[var(--text-3)]">
                <th className="pb-1 pr-3 font-medium">Answer</th>
                <th className="pb-1 pr-3 font-medium">Question</th>
                <th className="pb-1 pr-3 font-medium">Engine</th>
                <th className="pb-1 font-medium">Who named the brand</th>
              </tr>
            </thead>
            <tbody>
              {a.disagreements.map((d) => (
                <tr key={d.result_id} className="border-t border-[var(--border)]">
                  <td className="py-1 pr-3">
                    <Link
                      className="underline"
                      href={`/admin/${slug}/runs/${d.run_id}/results/${d.result_id}`}
                    >
                      #{d.result_id}
                    </Link>
                  </td>
                  <td className="py-1 pr-3">{d.query_text}</td>
                  <td className="py-1 pr-3">{d.surface}</td>
                  <td className="py-1">{d.reader_named ? "reader only" : "detector only"}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
