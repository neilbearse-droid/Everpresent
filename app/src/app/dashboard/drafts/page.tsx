import Link from "next/link";
import { apiFetch, type DraftIndexItem, type Me, type PreflightOverview } from "@/lib/api";
import { DashNav } from "@/components/dash-nav";
import { NoOrgNotice } from "@/components/no-org-notice";
import { PageLead } from "@/components/page-lead";
import { DraftCard } from "./draft-card";
import { PreflightPanel } from "./preflight-panel";

/**
 * Every draft the account has generated, kept. A draft used to live only on
 * the page that made it, until the client left; pressing the button again
 * paid for another. Here each one can be reopened, copied, downloaded and
 * marked approved, published or dismissed.
 */
export default async function DraftsPage({
  searchParams,
}: {
  searchParams: Promise<{ test?: string }>;
}) {
  const { test } = await searchParams;
  const [me, drafts, preflight] = await Promise.all([
    apiFetch<Me>("/api/me"),
    apiFetch<DraftIndexItem[]>("/api/tenant/content/drafts/index?bodies=true"),
    apiFetch<PreflightOverview>("/api/tenant/preflight"),
  ]);
  if (drafts.status === 403) {
    return <NoOrgNotice active="Drafts" isSuperadmin={me.data?.is_superadmin} detail={drafts.error} />;
  }
  const all = drafts.data ?? [];
  const live = all.filter((d) => d.status !== "dismissed");
  const dismissed = all.filter((d) => d.status === "dismissed");
  const waiting = live.filter((d) => d.status === "draft").length;

  return (
    <main className="mx-auto max-w-[1100px] px-6 pb-16">
      <DashNav active="Drafts" isSuperadmin={me.data?.is_superadmin} />
      <PageLead
        tells={
          !drafts.ok
            ? "The drafts could not be loaded. Try again shortly."
            : all.length === 0
              ? "No drafts yet."
              : `${live.length} saved ${live.length === 1 ? "draft" : "drafts"}${waiting > 0 ? `, ${waiting} not yet reviewed` : ""}.`
        }
        act={
          all.length === 0
            ? "Generate one from a wrong fact on the Scorecard or a missed search on Sub-questions."
            : waiting > 0
              ? "Review each draft, then mark it approved or published."
              : "Nothing waiting for review."
        }
        tone="neutral"
      />

      {all.length === 0 && drafts.ok && (
        <p className="text-[13px] text-[var(--text-2)]">
          <Link href="/dashboard/scorecard" className="bp-link">
            Scorecard
          </Link>
          <span className="px-2 text-[var(--border-strong)]">·</span>
          <Link href="/dashboard/fanout" className="bp-link">
            Sub-questions
          </Link>
        </p>
      )}

      {/* The pre-flight test: a draft, or pasted text, tried against the pages
          engines already cite. Left out if its data did not arrive. */}
      {preflight.ok && preflight.data && (
        <PreflightPanel
          overview={preflight.data}
          drafts={live.map((d) => ({ id: d.id, title: d.title }))}
          initialDraftId={test && /^\d+$/.test(test) ? Number(test) : null}
        />
      )}

      <div className="flex flex-col gap-4">
        {live.map((d) => (
          <DraftCard key={d.id} draft={d} />
        ))}
      </div>

      {dismissed.length > 0 && (
        <details className="mt-8">
          <summary className="cursor-pointer text-[13px] font-medium text-[var(--text-2)]">
            Dismissed ({dismissed.length})
          </summary>
          <div className="mt-3 flex flex-col gap-4">
            {dismissed.map((d) => (
              <DraftCard key={d.id} draft={d} />
            ))}
          </div>
        </details>
      )}
    </main>
  );
}
