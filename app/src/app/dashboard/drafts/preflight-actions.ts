"use server";

import { revalidatePath } from "next/cache";
import { apiFetch, type PreflightTest } from "@/lib/api";

export type PreflightStartState =
  | { ok: true; test: PreflightTest }
  | { ok: false; message: string }
  | null;

/** Start a pre-flight test. The engine calls run in the worker; this only
 * stores the test and returns it as queued. */
export async function startPreflight(
  _prev: PreflightStartState,
  formData: FormData,
): Promise<PreflightStartState> {
  const queryId = Number(formData.get("query_id"));
  const source = String(formData.get("source") ?? "");
  const text = String(formData.get("text") ?? "");
  const currentUrl = String(formData.get("current_url") ?? "").trim();
  if (!Number.isInteger(queryId) || queryId <= 0) {
    return { ok: false, message: "Pick the question this text answers." };
  }
  const draftId = source.startsWith("draft:") ? Number(source.slice(6)) : null;
  if (draftId === null && !text.trim()) {
    return { ok: false, message: "Paste the text to test, or pick a saved draft." };
  }
  const res = await apiFetch<PreflightTest>("/api/tenant/preflight", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      query_id: queryId,
      draft_id: draftId,
      text: draftId === null ? text : "",
      current_url: currentUrl,
    }),
  });
  if (!res.ok || !res.data) {
    return { ok: false, message: res.error ?? "The test was not started. Try again shortly." };
  }
  revalidatePath("/dashboard/drafts");
  return { ok: true, test: res.data };
}
