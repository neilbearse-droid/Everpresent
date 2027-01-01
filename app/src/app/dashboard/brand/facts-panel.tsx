"use client";

import { useActionState, useState } from "react";
import type { ClientBrandFact } from "@/lib/api";
import { addFact, deleteFact, updateFact, type FactState } from "./actions";

function FactRow({ fact }: { fact: ClientBrandFact }) {
  const [editing, setEditing] = useState(false);
  const [saved, save, saving] = useActionState<FactState, FormData>(async (prev, formData) => {
    const result = await updateFact(fact.id, prev, formData);
    if (result?.ok) setEditing(false);  // stay open on an error, with the message
    return result;
  }, null);
  const [removed, remove, removing] = useActionState<FactState, FormData>(
    deleteFact.bind(null, fact.id),
    null,
  );
  const error = (saved && !saved.ok && saved.message) || (removed && !removed.ok && removed.message);

  return (
    <li className="flex flex-wrap items-center justify-between gap-x-3 gap-y-1.5 border-t border-[var(--border)] py-2 text-sm first:border-t-0">
      <div className="min-w-0 flex-1">
        <span className="chip mr-2 text-[10px]">{fact.category}</span>
        <span className="font-medium text-[var(--text)]">{fact.label}</span>
        {editing ? (
          <form action={save} className="mt-1.5 flex flex-wrap items-center gap-2">
            <input
              name="expected"
              defaultValue={fact.expected}
              maxLength={300}
              required
              aria-label={fact.kind === "disallowed" ? "Phrase that must never appear" : "Correct value"}
              className="field px-2 py-1 text-sm"
            />
            <button disabled={saving} className="btn btn-ghost px-2.5 py-1 text-[12px] disabled:opacity-50">
              {saving ? "Saving…" : "Save"}
            </button>
            <button
              type="button"
              onClick={() => setEditing(false)}
              className="text-xs text-[var(--text-3)] underline-offset-2 hover:underline"
            >
              Cancel
            </button>
          </form>
        ) : (
          <span className="ml-2 text-xs text-[var(--text-3)]">
            {fact.kind === "disallowed" ? "must never say" : "correct value"}:{" "}
            <span className="font-mono text-[var(--text-2)]">{fact.expected}</span>
            <span className="ml-2">
              (looked for as “{[fact.subject, ...fact.aliases].join("”, “")}”)
            </span>
          </span>
        )}
        {error && <span className="ml-2 text-xs text-[var(--neg)]">{error}</span>}
      </div>
      {!editing && (
        <div className="flex items-center gap-3">
          <button
            type="button"
            onClick={() => setEditing(true)}
            className="text-xs text-[var(--text-3)] underline-offset-2 hover:text-[var(--text)] hover:underline"
          >
            Edit
          </button>
          <form action={remove}>
            <button
              disabled={removing}
              className="text-xs text-[var(--text-3)] underline-offset-2 hover:text-[var(--neg)] hover:underline disabled:opacity-50"
            >
              Remove
            </button>
          </form>
        </div>
      )}
    </li>
  );
}

/**
 * The client's own fact sheet: what AI answers are checked against. Same
 * fields as the operator's panel, with the words a client would use.
 */
export function FactsPanel({ facts }: { facts: ClientBrandFact[] }) {
  const [state, action, pending] = useActionState<FactState, FormData>(addFact, null);

  return (
    <section id="facts" className="card mb-6 scroll-mt-24 p-5">
      <h2 className="text-[15px] font-semibold tracking-[-0.01em]">Your facts</h2>
      <p className="mt-1 max-w-3xl text-[13px] leading-relaxed text-[var(--text-2)]">
        Each answer is checked against these. A figure (a price, a founding year, a head count)
        is flagged when an answer gives a different number for it; a phrase that must never
        appear is flagged whenever an answer uses it. A new fact applies from the next run.
      </p>

      {facts.length === 0 ? (
        <p className="mt-4 text-sm text-[var(--text-2)]">
          No facts yet, so wrong claims cannot be caught. Add the two or three that would hurt
          most if an AI answer got them wrong.
        </p>
      ) : (
        <ul className="mt-4">
          {facts.map((f) => (
            <FactRow key={f.id} fact={f} />
          ))}
        </ul>
      )}

      <form action={action} className="mt-5 grid gap-2 border-t border-[var(--border)] pt-4 sm:grid-cols-2">
        <label className="text-xs text-[var(--text-2)]">
          What the fact is
          <input name="label" required maxLength={200} placeholder="e.g. Starter plan price" className="field mt-1 w-full px-2.5 py-1.5 text-sm" />
        </label>
        <label className="text-xs text-[var(--text-2)]">
          Group (optional)
          <input name="category" maxLength={60} placeholder="pricing, history, coverage…" className="field mt-1 w-full px-2.5 py-1.5 text-sm" />
        </label>
        <label className="text-xs text-[var(--text-2)]">
          The word an answer would use for it
          <input name="subject" required maxLength={120} placeholder="e.g. Starter plan" className="field mt-1 w-full px-2.5 py-1.5 text-sm" />
        </label>
        <label className="text-xs text-[var(--text-2)]">
          Other words for it, comma-separated (optional)
          <input name="aliases" placeholder="e.g. basic plan, entry plan" className="field mt-1 w-full px-2.5 py-1.5 text-sm" />
        </label>
        <label className="text-xs text-[var(--text-2)]">
          Kind of check
          <select name="kind" defaultValue="numeric" className="field mt-1 w-full px-2.5 py-1.5 text-sm">
            <option value="numeric">A figure: the correct value</option>
            <option value="disallowed">A phrase that must never appear</option>
          </select>
        </label>
        <label className="text-xs text-[var(--text-2)]">
          The correct value, or the forbidden phrase
          <input name="expected" required maxLength={300} placeholder="e.g. $29 a month" className="field mt-1 w-full px-2.5 py-1.5 text-sm" />
        </label>
        <div className="sm:col-span-2">
          <button
            disabled={pending}
            className="rounded-md bg-[var(--ink)] px-3 py-1.5 text-sm font-medium text-[var(--ink-text)] hover:bg-[var(--ink-hover)] disabled:opacity-50"
          >
            {pending ? "Adding…" : "Add fact"}
          </button>
          {state && (
            <span className={`ml-3 text-xs ${state.ok ? "text-[var(--pos)]" : "text-[var(--neg)]"}`}>
              {state.message}
            </span>
          )}
        </div>
      </form>
    </section>
  );
}
