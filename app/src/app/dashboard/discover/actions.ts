"use server";

import { revalidatePath } from "next/cache";
import { apiFetch, type TrackingSuggestion } from "@/lib/api";

export type DiscoverState = { ok: boolean; message: string } | null;

const SENT = "Sent to your operator. Nothing changes until they approve it.";

/** Ask the operator to act on a suggestion. A suggested question may carry
 * the client's own wording in the form's `text` field. */
export async function askToTrack(
  id: number,
  _prev: DiscoverState,
  formData: FormData,
): Promise<DiscoverState> {
  const text = String(formData.get("text") ?? "").trim();
  const res = await apiFetch<TrackingSuggestion>(`/api/tenant/discovery/${id}/request`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(text ? { text } : {}),
  });
  if (!res.ok) return { ok: false, message: res.error ?? "Could not send the request" };
  revalidatePath("/dashboard/discover");
  return { ok: true, message: SENT };
}

/** Dismiss a suggestion, or withdraw a request that is still waiting. */
export async function dismiss(
  id: number,
  _prev: DiscoverState,
  _formData: FormData,
): Promise<DiscoverState> {
  const res = await apiFetch<TrackingSuggestion>(`/api/tenant/discovery/${id}/dismiss`, {
    method: "POST",
  });
  if (!res.ok) return { ok: false, message: res.error ?? "Could not dismiss it" };
  revalidatePath("/dashboard/discover");
  return { ok: true, message: "" };
}

/** Ask for a question or a rival the client typed. */
export async function askForOwn(
  _prev: DiscoverState,
  formData: FormData,
): Promise<DiscoverState> {
  const kind = String(formData.get("kind") ?? "question");
  const text = String(formData.get("text") ?? "").trim();
  if (!text) return { ok: false, message: "Type the question or the rival's name." };
  const res = await apiFetch<TrackingSuggestion>("/api/tenant/discovery/requests", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ kind, text }),
  });
  if (!res.ok) return { ok: false, message: res.error ?? "Could not send the request" };
  revalidatePath("/dashboard/discover");
  return { ok: true, message: SENT };
}
