import type { ReactNode } from "react";
import { apiFetch, type Recommendation } from "@/lib/api";
import { BAND_LABEL, forScreen, rankedList, recHref } from "@/lib/recs";
import { PageLead } from "./page-lead";

/**
 * A screen's two opening lines, with the priority action taken from the one
 * ranked recommendation list: the highest-ranked open recommendation whose
 * evidence is on this screen, with its place on the list and a link to its
 * card. A screen's own words (`act`) are used only when nothing ranked
 * belongs here, so no screen argues with the list.
 */
export async function ScreenLead({
  screen,
  tells,
  act,
  href,
  hrefLabel,
  tone,
}: {
  /** The dashboard path segment: "citations", "pages", "engines", ... */
  screen: string;
  tells: ReactNode;
  act: ReactNode;
  href?: string;
  hrefLabel?: string;
  tone?: "good" | "bad" | "neutral";
}) {
  const recs = await apiFetch<Recommendation[]>("/api/tenant/recommendations");
  const ranked = rankedList(recs.data ?? []);
  const here = forScreen(ranked, screen);
  if (here.length === 0) {
    return <PageLead tells={tells} act={act} href={href} hrefLabel={hrefLabel} tone={tone} />;
  }
  const [top, ...rest] = here;
  const band = top.rec.impact?.band;
  return (
    <PageLead
      tells={tells}
      tone={tone}
      act={<span className="font-semibold">{top.rec.title}</span>}
      meta={`#${top.rank} of ${ranked.length}${band ? ` · ${BAND_LABEL[band]}` : ""}`}
      href={recHref(top.rec.id)}
      hrefLabel="How to do it"
      more={rest.slice(0, 2).map(({ rec, rank }) => ({ rank, title: rec.title, href: recHref(rec.id) }))}
    />
  );
}
