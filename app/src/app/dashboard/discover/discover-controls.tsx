"use client";

import { useActionState } from "react";
import { askForOwn, askToTrack, dismiss, type DiscoverState } from "./actions";

function Note({ state }: { state: DiscoverState }) {
  if (!state || !state.message) return null;
  return (
    <span className={`text-xs ${state.ok ? "text-[var(--text-3)]" : "text-[var(--neg)]"}`}>
      {state.message}
    </span>
  );
}

/** "Ask to track" (or "Ask to pause") and "Dismiss" for one suggestion. A
 * suggested question is a search string, so it comes with a box to reword
 * it as a person would ask it. */
export function SuggestionActions({
  id,
  askLabel,
  reword,
}: {
  id: number;
  askLabel: string;
  /** The search string to start from, for question suggestions. */
  reword?: string;
}) {
  const [asked, ask, asking] = useActionState<DiscoverState, FormData>(
    askToTrack.bind(null, id),
    null,
  );
  const [dismissed, drop, dropping] = useActionState<DiscoverState, FormData>(
    dismiss.bind(null, id),
    null,
  );
  return (
    <div className="flex flex-col gap-1.5">
      <form action={ask} className="flex flex-wrap items-center gap-2">
        {reword !== undefined && (
          <input
            name="text"
            defaultValue={reword}
            maxLength={500}
            aria-label="The question as it will be asked"
            className="rounded-[var(--radius-sm)] border border-[var(--border)] bg-[var(--surface)] min-w-[16rem] flex-1 px-2 py-1 text-[13px]"
          />
        )}
        <button disabled={asking || dropping} className="btn px-2 py-1 text-[12px] disabled:opacity-50">
          {asking ? "…" : askLabel}
        </button>
        <button
          formAction={drop}
          disabled={asking || dropping}
          className="px-2 py-1 text-[12px] text-[var(--text-3)] hover:text-[var(--text-2)] disabled:opacity-50"
        >
          {dropping ? "…" : "Dismiss"}
        </button>
      </form>
      <Note state={asked} />
      <Note state={dismissed} />
    </div>
  );
}

/** Withdraw a request the operator has not decided yet. */
export function Withdraw({ id }: { id: number }) {
  const [state, action, pending] = useActionState<DiscoverState, FormData>(
    dismiss.bind(null, id),
    null,
  );
  return (
    <form action={action} className="inline-flex items-center gap-2">
      <button
        disabled={pending}
        className="px-2 py-1 text-[12px] text-[var(--text-3)] hover:text-[var(--text-2)] disabled:opacity-50"
      >
        {pending ? "…" : "Withdraw"}
      </button>
      <Note state={state} />
    </form>
  );
}

/** Ask for a question or a rival of your own. */
export function OwnRequestForm() {
  const [state, action, pending] = useActionState<DiscoverState, FormData>(askForOwn, null);
  return (
    <form action={action} className="flex flex-col gap-2">
      <div className="flex flex-wrap items-center gap-2">
        <select name="kind" defaultValue="question" aria-label="What to track" className="rounded-[var(--radius-sm)] border border-[var(--border)] bg-[var(--surface)] px-2 py-1.5 text-sm">
          <option value="question">A question</option>
          <option value="rival">A rival</option>
        </select>
        <input
          name="text"
          required
          maxLength={500}
          placeholder="The question as a customer would ask it, or the rival's name"
          aria-label="The question or the rival's name"
          className="rounded-[var(--radius-sm)] border border-[var(--border)] bg-[var(--surface)] min-w-[18rem] flex-1 px-2 py-1.5 text-sm"
        />
        <button disabled={pending} className="btn px-3 py-1.5 text-sm disabled:opacity-50">
          {pending ? "…" : "Ask to track"}
        </button>
      </div>
      <Note state={state} />
    </form>
  );
}
