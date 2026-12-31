import Link from "next/link";
import type { ReactNode } from "react";
import type { Run, RunDetail } from "@/lib/api";
import { surfaceLabel } from "@/lib/viz";
import { EngineMark } from "@/components/ui";

const STATUS_STYLES: Record<Run["status"], string> = {
  pending: "bg-[var(--surface-2)] text-[var(--text)]",
  running: "border border-[var(--border-strong)] bg-[var(--surface-2)] text-[var(--text)]",
  complete: "border border-[var(--border)] bg-[var(--surface)] text-[var(--pos)]",
  failed: "border border-[var(--border)] bg-[var(--surface)] text-[var(--neg)]",
  gated: "border border-[var(--border)] bg-[var(--surface)] text-[var(--warn-t)]",
  capped: "border border-[var(--border)] bg-[var(--surface)] text-[var(--warn-t)]",
};

// Plain words for the stored status codes.
const STATUS_LABELS: Record<Run["status"], string> = {
  pending: "waiting",
  running: "running",
  complete: "complete",
  failed: "failed",
  gated: "not approved",
  capped: "spend cap reached",
};

export function StatusBadge({ status }: { status: Run["status"] }) {
  return (
    <span className={`whitespace-nowrap rounded px-2 py-0.5 text-xs font-medium ${STATUS_STYLES[status]}`}>
      {STATUS_LABELS[status] ?? status}
    </span>
  );
}

function cutOff(counts: Record<string, number>): number {
  return Object.entries(counts)
    .filter(([k]) => k.startsWith("truncated:"))
    .reduce((n, [, v]) => n + (v ?? 0), 0);
}

export function RunsTable({
  runs,
  hrefBase,
  renderActions,
  showCost = false,
}: {
  /** Admin only. Run cost is internal (it reveals the margin). */
  showCost?: boolean;
  runs: Run[];
  hrefBase: string;
  /** Admin only: a control per row (e.g. Resume on a failed run). */
  renderActions?: (run: Run) => ReactNode;
}) {
  if (runs.length === 0) {
    return <p className="text-sm text-[var(--text-3)]">No runs yet.</p>;
  }
  return (
    <div className="card overflow-x-auto">
    <table className="bp-table w-full min-w-[760px] text-left">
      <thead>
        <tr>
          <th>Run</th>
          <th>Status</th>
          <th>Started by</th>
          <th>Engines</th>
          <th>Answers</th>
          {showCost && <th>Cost</th>}
          <th>Started</th>
            {renderActions && <th></th>}
        </tr>
      </thead>
      <tbody>
        {runs.map((run) => (
          <tr key={run.id}>
            <td>
              <Link href={`${hrefBase}/${run.id}`} className="text-[var(--accent)] hover:underline">
                #{run.id}
              </Link>
            </td>
            <td>
              <StatusBadge status={run.status} />
            </td>
            <td className="text-[var(--text-2)]">{run.trigger}</td>
            <td className="text-xs text-[var(--text-2)]">
              <span className="flex flex-wrap gap-1">
                {run.surface_set.map((x) => (
                  <span key={x} title={surfaceLabel(x)}>
                    <EngineMark surface={x} size={16} />
                  </span>
                ))}
              </span>
            </td>
            <td>
              {run.counts.completed ?? 0} / {run.counts.planned ?? 0}
              {(run.counts.withheld_by_cap ?? 0) > 0 && (
                <span className="ml-1 text-xs text-[var(--text-3)]">
                  ({run.counts.withheld_by_cap} held by cap)
                </span>
              )}
            </td>
            {showCost && <td className="tabular-nums">${(run.cost_usd ?? 0).toFixed(2)}</td>}
            <td className="whitespace-nowrap text-[var(--text-2)]">
              {run.started_at ? new Date(run.started_at).toLocaleString() : "—"}
            </td>
            {renderActions && <td>{renderActions(run)}</td>}
          </tr>
        ))}
      </tbody>
    </table>
    </div>
  );
}

/** `showCost`: admin only. Run cost is internal (it reveals the margin). */
export function RunDetailView({
  detail,
  hrefBase,
  showCost = false,
}: {
  detail: RunDetail;
  hrefBase: string;
  showCost?: boolean;
}) {
  const { run, results } = detail;
  const cost = showCost ? detail.cost_by_engine : undefined;
  return (
    <>
      <div className="mb-6 flex flex-wrap items-center gap-3 text-sm text-[var(--text-2)]">
        <StatusBadge status={run.status} />
        <span>started by: {run.trigger}</span>
        {showCost && <span>cost: ${(run.cost_usd ?? 0).toFixed(4)}</span>}
        <span>citations: {run.counts.citations ?? 0}</span>
        {showCost && cutOff(run.counts) > 0 && (
          <span title="Answers that stopped at the length cap, so the end is missing">
            cut off at the length cap: {cutOff(run.counts)}
          </span>
        )}
        {run.error && <span className="text-[var(--warn-t)]">{run.error}</span>}
      </div>
      {cost && cost.engines.length > 0 && (
        <div className="card mb-6 p-4">
          <div className="mb-2 flex items-baseline justify-between">
            <h2 className="text-sm font-medium">Cost by engine</h2>
            <span className="text-xs text-[var(--text-3)]">
              {cost.source === "live"
                ? "Booked as the run went"
                : "Summed from the stored answers"}
              {" · "}estimates from the price tables, not the provider invoice
            </span>
          </div>
          <table className="bp-table w-full max-w-xl text-left">
            <thead>
              <tr>
                <th>Engine</th>
                <th className="text-right">Answers</th>
                <th className="text-right">Cost</th>
                <th className="text-right">Share</th>
              </tr>
            </thead>
            <tbody>
              {cost.engines.map((e) => (
                <tr key={e.surface}>
                  <td>{e.label}</td>
                  <td className="text-right tabular-nums">{e.answers}</td>
                  <td className="text-right tabular-nums">${e.cost_usd.toFixed(2)}</td>
                  <td className="text-right tabular-nums">{e.share_pct}%</td>
                </tr>
              ))}
              {cost.reprobe && (
                <tr>
                  <td>
                    Fan-out re-probe
                    <span className="block text-xs text-[var(--text-3)]">
                      {cost.reprobe.by_surface.map((s) => `${s.label} $${s.cost_usd.toFixed(2)}`).join(" · ")}
                    </span>
                  </td>
                  <td className="text-right tabular-nums">{cost.reprobe.probes}</td>
                  <td className="text-right tabular-nums">${cost.reprobe.cost_usd.toFixed(2)}</td>
                  <td className="text-right tabular-nums">{cost.reprobe.share_pct}%</td>
                </tr>
              )}
              {cost.unattributed_usd >= 0.01 && (
                <tr>
                  <td className="text-[var(--text-3)]">Not attributed</td>
                  <td></td>
                  <td className="text-right tabular-nums">${cost.unattributed_usd.toFixed(2)}</td>
                  <td></td>
                </tr>
              )}
            </tbody>
          </table>
          {cost.by_kind && cost.by_kind.length > 0 && (
            <>
              <h2 className="mb-2 mt-5 text-sm font-medium">Cost by kind of call</h2>
              <table className="bp-table w-full max-w-xl text-left">
                <thead>
                  <tr>
                    <th>Kind</th>
                    <th className="text-right">Calls</th>
                    <th className="text-right">Cost</th>
                    <th className="text-right">Share</th>
                  </tr>
                </thead>
                <tbody>
                  {cost.by_kind.map((k) => (
                    <tr key={k.kind}>
                      <td>{k.label}</td>
                      <td className="text-right tabular-nums">{k.calls}</td>
                      <td className="text-right tabular-nums">${k.cost_usd.toFixed(2)}</td>
                      <td className="text-right tabular-nums">{k.share_pct}%</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </>
          )}
        </div>
      )}
      <div className="card overflow-x-auto">
      <table className="bp-table w-full min-w-[820px] text-left">
        <thead>
          <tr>
            <th>Question</th>
            <th>Persona</th>
            <th>Engine</th>
            <th>Status</th>
            <th>Citations</th>
            <th>Latency</th>
            <th></th>
          </tr>
        </thead>
        <tbody>
          {results.map(({ result, citations }) => (
            <tr key={result.id} className="align-top">
              <td className="max-w-xs">{result.query_text}</td>
              <td>
                {result.persona_name}
                <div className="text-xs text-[var(--text-3)]">{result.persona_segment}</div>
              </td>
              <td className="text-xs">{surfaceLabel(result.surface)}</td>
              <td>
                {result.status === "ok" ? (
                  <span className="text-[var(--pos)]">ok</span>
                ) : result.status === "blocked" ? (
                  // An anti-bot wall is missing data, not a brand-absence
                  // signal — show it distinctly, not as a hard error.
                  <span className="text-[var(--warn)]" title={result.error ?? ""}>
                    blocked
                  </span>
                ) : (
                  <span className="bp-neg text-xs" title={result.error ?? ""}>
                    error
                  </span>
                )}
              </td>
              <td>{citations.length}</td>
              <td className="whitespace-nowrap tabular-nums text-[var(--text-2)]">
                {result.latency_ms} ms
              </td>
              <td>
                {result.status === "ok" && (
                  <Link
                    href={`${hrefBase}/results/${result.id}`}
                    className="text-[var(--accent)] hover:underline"
                  >
                    <span className="whitespace-nowrap">View answer</span>
                  </Link>
                )}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
      </div>
    </>
  );
}
