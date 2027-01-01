"use server";

import { revalidatePath } from "next/cache";
import { apiFetch } from "@/lib/api";

export type DecisionState = { ok: boolean; message: string } | null;

/** Approve or decline a client's tracking request. A refused approval (the
 * plan is full, already tracked) comes back as the API's own sentence. */
export async function decideTrackingRequest(
  slug: string,
  id: number,
  decision: "approve" | "decline",
  _prev: DecisionState,
  formData: FormData,
): Promise<DecisionState> {
  const note = String(formData.get("note") ?? "").trim();
  const res = await apiFetch(`/api/admin/tenants/${slug}/tracking-requests/${id}/${decision}`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(decision === "decline" ? { note } : {}),
  });
  if (!res.ok) return { ok: false, message: res.error ?? "Could not save the decision" };
  revalidatePath(`/admin/${slug}`);
  return { ok: true, message: decision === "approve" ? "Approved." : "Declined." };
}
