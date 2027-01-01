"use client";

import { useEffect, useState } from "react";
import type { DraftIndexItem } from "@/lib/api";

// One request per page load, shared by every generate button on the page (a
// sub-questions page can show dozens).
let pending: Promise<DraftIndexItem[]> | null = null;

function loadIndex(): Promise<DraftIndexItem[]> {
  if (!pending) {
    pending = fetch("/dashboard/drafts/lookup", { cache: "no-store" })
      .then((r) => (r.ok ? (r.json() as Promise<DraftIndexItem[]>) : []))
      .catch(() => []);
    // Forget it shortly after, so the next page visit sees new drafts.
    void pending.finally(() => setTimeout(() => (pending = null), 5000));
  }
  return pending;
}

/** Drafts worth reopening: a dismissed one is as good as none. */
function usable(d: DraftIndexItem): boolean {
  return d.status !== "dismissed";
}

/** The saved draft for a fact or a sub-search, if there is one.
 * `undefined` while loading, `null` when there is none. */
export function useExistingDraft(
  match: { factId: number } | { shardId: number },
): DraftIndexItem | null | undefined {
  const [found, setFound] = useState<DraftIndexItem | null | undefined>(undefined);
  const factId = "factId" in match ? match.factId : null;
  const shardId = "shardId" in match ? match.shardId : null;
  useEffect(() => {
    let live = true;
    loadIndex().then((all) => {
      if (!live) return;
      const hit = all.find(
        (d) =>
          usable(d) &&
          (factId !== null
            ? d.source_kind === "accuracy" && d.fact_id === factId
            : d.source_kind === "fanout" && shardId !== null && d.shard_ids.includes(shardId)),
      );
      setFound(hit ?? null);
    });
    return () => {
      live = false;
    };
  }, [factId, shardId]);
  return found;
}

export function draftHref(id: number): string {
  return `/dashboard/drafts#draft-${id}`;
}
