import { apiFetch, type PreflightOverview } from "@/lib/api";

/** The pre-flight tests with their status, for the panel to poll while one
 * is running. Goes through the app so the browser never holds the API token. */
export async function GET() {
  const res = await apiFetch<PreflightOverview>("/api/tenant/preflight");
  if (!res.ok || !res.data) {
    return Response.json({ tests: [] }, { status: res.status || 502 });
  }
  return Response.json({ tests: res.data.tests }, { headers: { "Cache-Control": "no-store" } });
}
