import { apiFetch, type DraftIndexItem } from "@/lib/api";

/** The saved drafts without their bodies, for the "generate" buttons: each
 * one asks whether its draft already exists before offering to pay for
 * another. Goes through the app so the browser never holds the API token. */
export async function GET() {
  const res = await apiFetch<DraftIndexItem[]>("/api/tenant/content/drafts/index");
  if (!res.ok || !res.data) {
    return Response.json([], { status: res.status || 502 });
  }
  return Response.json(res.data, { headers: { "Cache-Control": "no-store" } });
}
