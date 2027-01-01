import { auth } from "@clerk/nextjs/server";
import { notFound } from "next/navigation";

const API_ORIGIN = process.env.API_ORIGIN ?? "http://localhost:8000";
const ALLOWED = new Set(["results.csv", "visibility.csv", "summary.pdf", "report.xlsx"]);

const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;

/** Streams tenant report downloads through the app so the browser never
 * needs the API bearer token. The dashboard's date range (?from=&to=, the
 * DateRange picker's URL state) is forwarded as the API's start/end, so a
 * download covers the dates on the screen it came from. */
export async function GET(
  request: Request,
  { params }: { params: Promise<{ file: string }> },
) {
  const { file } = await params;
  if (!ALLOWED.has(file)) notFound();
  const asked = new URL(request.url).searchParams;
  const range = new URLSearchParams();
  const from = asked.get("from") ?? asked.get("start");
  const to = asked.get("to") ?? asked.get("end");
  if (from && ISO_DATE.test(from)) range.set("start", from);
  if (to && ISO_DATE.test(to)) range.set("end", to);
  const query = range.toString() ? `?${range.toString()}` : "";
  const { getToken } = await auth();
  const token = await getToken();
  let upstream: Response;
  try {
    upstream = await fetch(`${API_ORIGIN}/api/tenant/reports/${file}${query}`, {
      headers: token ? { Authorization: `Bearer ${token}` } : {},
      cache: "no-store",
    });
  } catch {
    return new Response("The reporting service is unreachable. Try again shortly.", {
      status: 502,
    });
  }
  if (!upstream.ok) {
    return new Response(await upstream.text(), { status: upstream.status });
  }
  return new Response(upstream.body, {
    headers: {
      "Content-Type": upstream.headers.get("content-type") ?? "application/octet-stream",
      "Content-Disposition":
        upstream.headers.get("content-disposition") ?? `attachment; filename="${file}"`,
    },
  });
}
