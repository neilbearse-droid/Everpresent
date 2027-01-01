"use client";

import { useActionState } from "react";
import type { TrackingRequestsPayload, TrackingSuggestion } from "@/lib/api";
import { decideTrackingRequest, type DecisionState } from "./tracking-requests-actions";

const KIND: Record<TrackingSuggestion["kind"], string> = {
  question: "Add question",
  rival: "Add rival",
  pause: "Pause question",
};

function Decide({ slug, request }: { slug: string; request: TrackingSuggestion }) {
  const [approved, approve, approving] = useActionState<DecisionState, FormData>(
    decideTrackingRequest.bind(null, slug, request.id, "approve"),
    null,
  );
  const [declined, decline, declining] = useActionState<DecisionState, FormData>(
    decideTrackingRequest.bind(null, slug, request.id, "decline"),
    null,
  );
  const busy = approving || declining;
  const failed = [approved, declined].find((s) => s && !s.ok);
  return (
    <form action={approve} className="flex flex-col gap-1.5">
      <div className="flex flex-wrap items-center gap-2">
        <button disabled={busy} className="btn px-2 py-1 text-[12px] disabled:opacity-50">
          {approving ? "…" : "Approve"}
        </button>
        <input
          name="note"
          maxLength={300}
          placeholder="Reason, if declining (the client sees it)"
          aria-label="Reason for declining"
          className="min-w-[14rem] flex-1 rounded-[var(--radius-sm)] border border-[var(--border)] bg-[var(--surface)] px-2 py-1 text-xs"
        />
        <button
          formAction={decline}
          disabled={busy}
          className="rounded-[var(--radius-sm)] border border-[var(--border)] px-2 py-1 text-[12px] text-[var(--text-2)] disabled:opacity-50"
        >
          {declining ? "…" : "Decline"}
        </button>
      </div>
      {failed && <span className="text-xs text-[var(--neg)]">{failed.message}</span>}
    </form>
  );
}

/** Requests the client made on its Discover screen. Approving a question
 * adds it as an active question (inside the plan's limit), a rival is added
 * by name only (add aliases and domains through the config), a pause pauses
 * the question. Each decision is written to the audit log. */
export function TrackingRequestsPanel({
  slug,
  data,
}: {
  slug: string;
  data: TrackingRequestsPayload | null;
}) {
  const open = data?.open ?? [];
  const decided = data?.decided ?? [];
  return (
    <section className="card p-5 lg:col-span-3">
      <h2 className="mb-1 font-medium">Tracking requests ({open.length})</h2>
      <p className="mb-3 text-xs text-[var(--text-3)]">
        What the client asked to track or pause.
        {data && data.plan.max !== null
          ? ` The ${data.plan.plan} plan runs ${data.plan.max} questions; ${data.plan.active} are active${data.plan.full ? ", so a new question cannot be added until one is paused" : ""}.`
          : ""}
      </p>
      {!data ? (
        <p className="text-sm text-[var(--text-2)]">Requests are unavailable right now.</p>
      ) : open.length === 0 ? (
        <p className="text-sm text-[var(--text-2)]">No open requests.</p>
      ) : (
        <ul className="space-y-4">
          {open.map((r) => (
            <li key={r.id} className="border-t border-[var(--border)] pt-3 first:border-t-0 first:pt-0">
              <p className="text-sm">
                <span className="chip mr-2">{KIND[r.kind]}</span>
                <span className="font-semibold">{r.text}</span>
                {r.evidence.will_be_branded && <span className="chip ml-2">will be branded</span>}
              </p>
              <p className="mt-1 text-xs text-[var(--text-2)]">
                {r.evidence.summary}
                {r.evidence.searched_as ? ` Engines searched: "${r.evidence.searched_as}".` : ""}
                {r.evidence.domain ? ` Likely site: ${r.evidence.domain}.` : ""}
              </p>
              <p className="mb-2 mt-1 text-xs text-[var(--text-3)]">
                Asked by {r.requested_by ?? "the client"}
              </p>
              <Decide slug={slug} request={r} />
            </li>
          ))}
        </ul>
      )}
      {decided.length > 0 && (
        <details className="mt-4">
          <summary className="cursor-pointer text-xs text-[var(--text-3)]">
            Recent decisions ({decided.length})
          </summary>
          <ul className="mt-2 space-y-1 text-xs text-[var(--text-2)]">
            {decided.map((r) => (
              <li key={r.id}>
                {r.status === "approved" ? "Approved" : "Declined"} · {KIND[r.kind]} · {r.text}
                {r.decided_by ? ` · ${r.decided_by}` : ""}
              </li>
            ))}
          </ul>
        </details>
      )}
    </section>
  );
}
