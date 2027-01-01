"use server";

import { revalidatePath } from "next/cache";
import { apiFetch } from "@/lib/api";

export type FactState = { ok: boolean; message: string } | null;

export async function addFact(_prev: FactState, formData: FormData): Promise<FactState> {
  const aliases = String(formData.get("aliases") ?? "")
    .split(",")
    .map((a) => a.trim())
    .filter(Boolean);
  const res = await apiFetch("/api/tenant/brand-facts", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      category: String(formData.get("category") ?? "").trim() || "general",
      label: String(formData.get("label") ?? "").trim(),
      subject: String(formData.get("subject") ?? "").trim(),
      aliases,
      kind: String(formData.get("kind") ?? "numeric"),
      expected: String(formData.get("expected") ?? "").trim(),
    }),
  });
  if (!res.ok) return { ok: false, message: res.error ?? "Could not add the fact" };
  revalidatePath("/dashboard/brand");
  return { ok: true, message: "Added. Answers are checked against it from the next run." };
}

export async function updateFact(
  factId: number,
  _prev: FactState,
  formData: FormData,
): Promise<FactState> {
  const res = await apiFetch(`/api/tenant/brand-facts/${factId}`, {
    method: "PATCH",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ expected: String(formData.get("expected") ?? "").trim() }),
  });
  if (!res.ok) return { ok: false, message: res.error ?? "Could not save the fact" };
  revalidatePath("/dashboard/brand");
  return { ok: true, message: "Saved." };
}

export async function deleteFact(
  factId: number,
  _prev: FactState,
  _formData: FormData,
): Promise<FactState> {
  const res = await apiFetch(`/api/tenant/brand-facts/${factId}`, { method: "DELETE" });
  if (!res.ok) return { ok: false, message: res.error ?? "Could not remove the fact" };
  revalidatePath("/dashboard/brand");
  return { ok: true, message: "Removed." };
}
