"use server";

import { revalidatePath } from "next/cache";
import { apiFetch, type AccessWebhook, type NewAccessToken } from "@/lib/api";

/** `token` and `secret` are set once, by the call that created them, so the
 * panel can show them; they are not stored anywhere on this side. */
export type AccessState = {
  ok: boolean;
  message: string;
  token?: string;
  secret?: string;
} | null;

const PAGE = "/dashboard/settings";

export async function createToken(_prev: AccessState, formData: FormData): Promise<AccessState> {
  const res = await apiFetch<NewAccessToken>("/api/tenant/access/tokens", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ name: String(formData.get("name") ?? "").trim() }),
  });
  if (!res.ok || !res.data) return { ok: false, message: res.error ?? "Could not create the token" };
  revalidatePath(PAGE);
  return { ok: true, message: "Token created.", token: res.data.token };
}

export async function revokeToken(
  tokenId: number,
  _prev: AccessState,
  _formData: FormData,
): Promise<AccessState> {
  const res = await apiFetch(`/api/tenant/access/tokens/${tokenId}`, { method: "DELETE" });
  if (!res.ok) return { ok: false, message: res.error ?? "Could not revoke the token" };
  revalidatePath(PAGE);
  return { ok: true, message: "Revoked." };
}

export async function addWebhook(_prev: AccessState, formData: FormData): Promise<AccessState> {
  const res = await apiFetch<AccessWebhook>("/api/tenant/access/webhooks", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      url: String(formData.get("url") ?? "").trim(),
      kind: String(formData.get("kind") ?? "slack"),
    }),
  });
  if (!res.ok || !res.data) return { ok: false, message: res.error ?? "Could not add the webhook" };
  revalidatePath(PAGE);
  return {
    ok: true,
    message: "Added. Use “Send a test” to check it.",
    secret: res.data.secret,
  };
}

export async function removeWebhook(
  webhookId: number,
  _prev: AccessState,
  _formData: FormData,
): Promise<AccessState> {
  const res = await apiFetch(`/api/tenant/access/webhooks/${webhookId}`, { method: "DELETE" });
  if (!res.ok) return { ok: false, message: res.error ?? "Could not remove the webhook" };
  revalidatePath(PAGE);
  return { ok: true, message: "Removed." };
}

export async function testWebhook(
  webhookId: number,
  _prev: AccessState,
  _formData: FormData,
): Promise<AccessState> {
  const res = await apiFetch<{ ok: boolean; status: string }>(
    `/api/tenant/access/webhooks/${webhookId}/test`,
    { method: "POST" },
  );
  if (!res.ok || !res.data) return { ok: false, message: res.error ?? "Could not send the test" };
  revalidatePath(PAGE);
  return res.data.ok
    ? { ok: true, message: "Test sent and accepted." }
    : { ok: false, message: `The test was not accepted (${res.data.status}).` };
}
