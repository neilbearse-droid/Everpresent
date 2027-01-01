"use server";

import { revalidatePath } from "next/cache";
import { apiFetch } from "@/lib/api";

export type DraftStatusState = { ok: boolean; message: string } | null;

const STATUSES = new Set(["draft", "approved", "published", "dismissed"]);

export async function setDraftStatus(
  draftId: number,
  _prev: DraftStatusState,
  formData: FormData,
): Promise<DraftStatusState> {
  const status = String(formData.get("status") ?? "");
  if (!STATUSES.has(status)) return { ok: false, message: "Unknown status" };
  const res = await apiFetch(`/api/tenant/content/drafts/${draftId}`, {
    method: "PATCH",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ status }),
  });
  if (!res.ok) return { ok: false, message: res.error ?? "Could not save the status" };
  revalidatePath("/dashboard/drafts");
  return { ok: true, message: "Saved." };
}
