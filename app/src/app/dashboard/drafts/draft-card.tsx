"use client";

import { useActionState, useEffect, useState } from "react";
import type { DraftIndexItem } from "@/lib/api";
import { fmtDate } from "@/lib/viz";
import { setDraftStatus, type DraftStatusState } from "./actions";

const STATUS_LABEL: Record<string, string> = {
  draft: "Draft",
  approved: "Approved",
  published: "Published",
  dismissed: "Dismissed",
};

const KIND_LABEL: Record<string, string> = {
  accuracy: "Correction",
  fanout: "Content brief",
  recommendation: "Recommendation draft",
};

function fileName(title: string, id: number): string {
  const slug = title
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 60);
  return `${slug || `draft-${id}`}.md`;
}

/** The draft as a Markdown file: the title as a heading unless the body
 * already opens with one. */
function asMarkdown(d: DraftIndexItem): string {
  const body = d.body ?? "";
  return body.trimStart().startsWith("#") ? body : `# ${d.title}\n\n${body}`;
}

export function DraftCard({ draft }: { draft: DraftIndexItem }) {
  const [open, setOpen] = useState(false);
  const [copied, setCopied] = useState<"" | "ok" | "failed">("");
  const [state, action, pending] = useActionState<DraftStatusState, FormData>(
    setDraftStatus.bind(null, draft.id),
    null,
  );

  // A link from a generate button lands on #draft-<id>: open that one.
  useEffect(() => {
    if (window.location.hash === `#draft-${draft.id}`) setOpen(true);
  }, [draft.id]);

  async function copy() {
    try {
      await navigator.clipboard.writeText(asMarkdown(draft));
      setCopied("ok");
    } catch {
      setCopied("failed");
    }
    setTimeout(() => setCopied(""), 2500);
  }

  function download() {
    const url = URL.createObjectURL(
      new Blob([asMarkdown(draft)], { type: "text/markdown;charset=utf-8" }),
    );
    const a = document.createElement("a");
    a.href = url;
    a.download = fileName(draft.title, draft.id);
    document.body.appendChild(a);
    a.click();
    a.remove();
    URL.revokeObjectURL(url);
  }

  return (
    <section id={`draft-${draft.id}`} className="card scroll-mt-24 p-4">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div className="min-w-0 flex-1">
          <div className="flex flex-wrap items-center gap-2">
            <span className="chip text-[10px]">{KIND_LABEL[draft.source_kind] ?? "Draft"}</span>
            <h2 className="text-sm font-semibold text-[var(--text)]">
              {draft.title || "Untitled draft"}
            </h2>
          </div>
          <p className="mt-1.5 text-[13px] leading-relaxed text-[var(--text-2)]">{draft.purpose}</p>
          <p className="mt-1 text-xs text-[var(--text-3)]">
            Last generated {fmtDate(draft.updated_at.slice(0, 10))}
          </p>
        </div>
        <form action={action} className="flex items-center gap-2">
          <label className="text-xs text-[var(--text-3)]" htmlFor={`status-${draft.id}`}>
            Status
          </label>
          <select
            id={`status-${draft.id}`}
            name="status"
            defaultValue={draft.status}
            disabled={pending}
            onChange={(e) => e.currentTarget.form?.requestSubmit()}
            className="field px-2 py-1 text-xs"
          >
            {Object.entries(STATUS_LABEL).map(([value, label]) => (
              <option key={value} value={value}>
                {label}
              </option>
            ))}
          </select>
          {state && !state.ok && <span className="text-xs text-[var(--neg)]">{state.message}</span>}
        </form>
      </div>

      <div className="mt-3 flex flex-wrap items-center gap-2">
        <button
          onClick={() => setOpen(!open)}
          aria-expanded={open}
          className="btn btn-ghost px-2.5 py-1 text-[12px]"
        >
          {open ? "Close" : "Open"}
        </button>
        <button onClick={copy} className="btn btn-ghost px-2.5 py-1 text-[12px]">
          {copied === "ok" ? "Copied" : copied === "failed" ? "Copy failed: open and select" : "Copy"}
        </button>
        <button onClick={download} className="btn btn-ghost px-2.5 py-1 text-[12px]">
          Download (.md)
        </button>
        {draft.status !== "dismissed" && (
          // A full navigation, so the test form opens with this draft picked.
          <a
            href={`/dashboard/drafts?test=${draft.id}#preflight`}
            className="btn btn-ghost px-2.5 py-1 text-[12px]"
          >
            Test before you ship
          </a>
        )}
      </div>

      {open && (
        <div className="mt-3 rounded-md border border-[var(--border)] bg-[var(--inset)] p-3">
          <pre className="max-h-[32rem] overflow-auto whitespace-pre-wrap font-sans text-[13px] leading-relaxed text-[var(--text-2)]">
            {draft.body}
          </pre>
          <p className="mt-2 text-[11px] text-[var(--text-3)]">
            Written by an AI model ({draft.model || "model not recorded"}). Check every fact
            before you publish it.
          </p>
        </div>
      )}
    </section>
  );
}
