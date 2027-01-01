import { apiFetch, type DiscoveryPayload, type Me, type TrackingSuggestion } from "@/lib/api";
import { DashNav } from "@/components/dash-nav";
import { NoOrgNotice } from "@/components/no-org-notice";
import { PageLead } from "@/components/page-lead";
import { OwnRequestForm, SuggestionActions, Withdraw } from "./discover-controls";

const KIND_LABEL: Record<TrackingSuggestion["kind"], string> = {
  question: "Track question",
  rival: "Track rival",
  pause: "Pause question",
};

const LEFT_OUT: Record<string, string> = {
  restated: "one of your questions reworded",
  site: "limited to one website",
  navigational: "naming only you or one site",
  short: "keyword strings under three words",
};

function plural(n: number, word: string) {
  return `${n} ${word}${n === 1 ? "" : "s"}`;
}

function stateOf(r: TrackingSuggestion): { label: string; tone: string } {
  if (r.status === "requested") return { label: "Waiting for your operator", tone: "text-[var(--text-2)]" };
  if (r.status === "approved") {
    return { label: r.kind === "pause" ? "Approved: paused" : "Approved: tracked from the next run", tone: "text-[var(--pos)]" };
  }
  return { label: "Declined", tone: "text-[var(--text-3)]" };
}

function Section({
  title,
  count,
  intro,
  children,
}: {
  title: string;
  count: number;
  intro: string;
  children: React.ReactNode;
}) {
  return (
    <section className="card mb-5 p-4">
      <h2 className="text-sm font-medium text-[var(--text-2)]">
        {title} · <span className="font-semibold text-[var(--text)]">{count}</span>
      </h2>
      <p className="mb-3 mt-1 max-w-3xl text-xs text-[var(--text-3)]">{intro}</p>
      {children}
    </section>
  );
}

function Empty({ children }: { children: React.ReactNode }) {
  return <p className="text-sm text-[var(--text-2)]">{children}</p>;
}

function Row({
  s,
  askLabel,
  reword,
  children,
}: {
  s: TrackingSuggestion;
  askLabel: string;
  reword?: boolean;
  children?: React.ReactNode;
}) {
  return (
    <li className="border-t border-[var(--border)] py-3 first:border-t-0 first:pt-0">
      <p className="text-sm font-semibold text-[var(--text)]">{s.text}</p>
      {s.evidence.summary && (
        <p className="mt-1 max-w-3xl text-xs text-[var(--text-2)]">{s.evidence.summary}</p>
      )}
      {children}
      <div className="mt-2">
        <SuggestionActions id={s.id} askLabel={askLabel} reword={reword ? s.text : undefined} />
      </div>
    </li>
  );
}

export default async function DiscoverPage() {
  const [me, report] = await Promise.all([
    apiFetch<Me>("/api/me"),
    apiFetch<DiscoveryPayload>("/api/tenant/discovery"),
  ]);
  if (report.status === 403) {
    return <NoOrgNotice active="Discover" isSuperadmin={me.data?.is_superadmin} detail={report.error} />;
  }
  const data = report.data;
  const questions = data?.questions ?? [];
  const rivals = data?.rivals ?? [];
  const pauses = data?.pauses ?? [];
  const requests = data?.requests ?? [];
  const days = data?.window_days ?? 28;
  const t = data?.thresholds;
  const total = questions.length + rivals.length + pauses.length;
  const waiting = requests.filter((r) => r.status === "requested").length;
  const leftOut = Object.entries(data?.scan.questions.left_out ?? {}).filter(([, n]) => n > 0);

  const lead =
    total > 0
      ? {
          tells: `${plural(questions.length, "question")} and ${plural(rivals.length, "rival")} you don't track show up in your answers; ${plural(pauses.length, "question")} could be paused.`,
          act: "Ask to track the ones that matter; dismiss the rest.",
          tone: "neutral" as const,
        }
      : waiting > 0
        ? {
            tells: `${plural(waiting, "request")} waiting for your operator.`,
            act: "Nothing to do until they decide.",
            tone: "neutral" as const,
          }
        : {
            tells: `Nothing new to track in the last ${days} days.`,
            act: "Ask for a question or rival of your own below.",
            tone: "neutral" as const,
          };

  return (
    <main className="mx-auto max-w-[1400px] px-6 pb-16">
      <DashNav active="Discover" isSuperadmin={me.data?.is_superadmin} />
      <PageLead {...lead} />

      <section className="card mb-5 p-4">
        <p className="max-w-3xl text-sm text-[var(--text-2)]">
          Adding a question changes what is measured and what a run costs, so your operator
          approves each request before anything changes.
        </p>
        {data && data.plan.max !== null && (
          <p className="mt-2 text-xs text-[var(--text-3)]">
            Your {data.plan.plan} plan runs {data.plan.max} questions; {data.plan.active} are active.
            {data.plan.full && " A new question needs a paused one or a plan change first."}
          </p>
        )}
        <div className="mt-3">
          <OwnRequestForm />
        </div>
      </section>

      <Section
        title="Questions engines keep searching"
        count={questions.length}
        intro={`Searches the engines ran on ${t?.subsearch_answers ?? 3} or more answers in the last ${days} days while answering your questions. Each is a search string, not a question a person asked: reword it before you send it.`}
      >
        {questions.length === 0 ? (
          <Empty>
            {data && data.scan.questions.sub_searches > 0
              ? "No repeated search here that you don't already cover."
              : "No searches recorded yet. They appear after a run on engines that report them."}
          </Empty>
        ) : (
          <ul>
            {questions.map((s) => (
              <Row key={s.id} s={s} askLabel="Ask to track" reword>
                {s.evidence.will_be_branded && (
                  <p className="mt-1 text-xs text-[var(--text-3)]">
                    It names your brand, so it will be filed as a branded question and kept out of
                    your visibility score.
                  </p>
                )}
                {(s.evidence.names_rivals?.length ?? 0) > 0 && (
                  <p className="mt-1 text-xs text-[var(--text-3)]">
                    Names {s.evidence.names_rivals!.join(", ")}.
                  </p>
                )}
              </Row>
            ))}
          </ul>
        )}
        {leftOut.length > 0 && (
          <p className="mt-3 text-xs text-[var(--text-3)]">
            Left out: {leftOut.map(([k, n]) => `${n} ${LEFT_OUT[k] ?? k}`).join("; ")}.
          </p>
        )}
      </Section>

      <Section
        title="Rivals showing up"
        count={rivals.length}
        intro={`Names that are not on your rival list, on ${t?.rival_answers ?? 5} or more answers and ${t?.rival_engines ?? 2} or more engines in the last ${days} days.`}
      >
        {rivals.length === 0 ? (
          <Empty>
            {data && data.scan.rivals.answers_read > 0
              ? `No untracked name reaches that level in ${data.scan.rivals.answers_read} answers.`
              : "No answers have been read for untracked names yet."}
          </Empty>
        ) : (
          <ul>
            {rivals.map((s) => (
              <Row key={s.id} s={s} askLabel="Ask to track">
                {(s.evidence.questions?.length ?? 0) > 0 && (
                  <p className="mt-1 max-w-3xl text-xs text-[var(--text-3)]">
                    On: {s.evidence.questions!.join(" · ")}
                  </p>
                )}
              </Row>
            ))}
          </ul>
        )}
      </Section>

      <Section
        title="Questions that have stopped teaching you anything"
        count={pauses.length}
        intro={`Tracked questions with ${t?.stale_answers ?? 8} or more answers over ${t?.stale_runs ?? 3} or more runs where the result never varied. Pausing one frees a place in your plan; its history stays on the Queries page.`}
      >
        {pauses.length === 0 ? (
          <Empty>Every tracked question with enough answers still varies.</Empty>
        ) : (
          <ul>
            {pauses.map((s) => (
              <Row key={s.id} s={s} askLabel="Ask to pause" />
            ))}
          </ul>
        )}
      </Section>

      <section className="card p-4">
        <h2 className="mb-3 text-sm font-medium text-[var(--text-2)]">
          Your requests · <span className="font-semibold text-[var(--text)]">{requests.length}</span>
        </h2>
        {requests.length === 0 ? (
          <Empty>No requests yet.</Empty>
        ) : (
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead>
                <tr className="text-left text-xs text-[var(--text-3)]">
                  <th className="pb-2 pr-4 font-medium">Request</th>
                  <th className="pb-2 pr-4 font-medium">What</th>
                  <th className="pb-2 pr-4 font-medium">State</th>
                  <th className="pb-2 font-medium"></th>
                </tr>
              </thead>
              <tbody>
                {requests.map((r) => {
                  const st = stateOf(r);
                  return (
                    <tr key={r.id} className="border-t border-[var(--border)] align-top">
                      <td className="py-2.5 pr-4 text-xs text-[var(--text-2)]">{KIND_LABEL[r.kind]}</td>
                      <td className="py-2.5 pr-4 font-medium text-[var(--text)]">{r.text}</td>
                      <td className={`py-2.5 pr-4 text-xs ${st.tone}`}>
                        {st.label}
                        {r.evidence.operator_note && (
                          <span className="block text-[var(--text-3)]">{r.evidence.operator_note}</span>
                        )}
                      </td>
                      <td className="py-2.5">{r.status === "requested" && <Withdraw id={r.id} />}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </section>
    </main>
  );
}
