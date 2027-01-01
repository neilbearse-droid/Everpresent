"use client";

import { useActionState, useState } from "react";
import type { AccessSettings, AccessToken, AccessWebhook } from "@/lib/api";
import {
  addWebhook,
  createToken,
  removeWebhook,
  revokeToken,
  testWebhook,
  type AccessState,
} from "./actions";

function day(iso: string | null): string {
  if (!iso) return "";
  // The API returns UTC, sometimes without a suffix.
  const d = new Date(/[zZ]|[+-]\d\d:\d\d$/.test(iso) ? iso : `${iso}Z`);
  if (Number.isNaN(d.getTime())) return "";
  return d.toLocaleDateString("en-US", {
    year: "numeric",
    month: "short",
    day: "numeric",
    timeZone: "UTC",
  });
}

function Note({ state }: { state: AccessState }) {
  if (!state) return null;
  return (
    <span className={`text-xs ${state.ok ? "text-[var(--pos)]" : "text-[var(--neg)]"}`}>
      {state.message}
    </span>
  );
}

/** A value shown once (a new token, a signing secret) with a copy button. */
function ShownOnce({ label, value, note }: { label: string; value: string; note: string }) {
  const [copied, setCopied] = useState(false);
  return (
    <div className="mt-3 rounded-md border border-[var(--border)] bg-[var(--surface-2)] p-3">
      <p className="text-[13px] font-medium text-[var(--text)]">{label}</p>
      <div className="mt-1.5 flex flex-wrap items-center gap-2">
        <code className="min-w-0 flex-1 break-all font-mono text-[12.5px] text-[var(--text)]">
          {value}
        </code>
        <button
          type="button"
          onClick={async () => {
            try {
              await navigator.clipboard.writeText(value);
              setCopied(true);
            } catch {
              setCopied(false); // no clipboard access: the text is selectable
            }
          }}
          className="btn btn-ghost px-2.5 py-1 text-[12px]"
        >
          {copied ? "Copied" : "Copy"}
        </button>
      </div>
      <p className="mt-1.5 text-xs text-[var(--text-3)]">{note}</p>
    </div>
  );
}

function TokenRow({ token }: { token: AccessToken }) {
  const [state, revoke, pending] = useActionState<AccessState, FormData>(
    revokeToken.bind(null, token.id),
    null,
  );
  return (
    <li className="flex flex-wrap items-center justify-between gap-x-3 gap-y-1 border-t border-[var(--border)] py-2 text-sm first:border-t-0">
      <div className="min-w-0">
        <span className="font-medium text-[var(--text)]">{token.name}</span>
        <span className="ml-2 font-mono text-xs text-[var(--text-3)]">{token.prefix}…</span>
        <span className="ml-2 text-xs text-[var(--text-3)]">
          made {day(token.created_at)}
          {token.created_by ? ` by ${token.created_by}` : ""},{" "}
          {token.last_used_at ? `last used ${day(token.last_used_at)}` : "never used"}
        </span>
      </div>
      <form action={revoke} className="flex items-center gap-2">
        {state && !state.ok && <Note state={state} />}
        <button
          disabled={pending}
          className="text-xs text-[var(--text-3)] underline-offset-2 hover:text-[var(--neg)] hover:underline disabled:opacity-50"
        >
          {pending ? "Revoking…" : "Revoke"}
        </button>
      </form>
    </li>
  );
}

function WebhookRow({ hook }: { hook: AccessWebhook }) {
  const [tested, test, testing] = useActionState<AccessState, FormData>(
    testWebhook.bind(null, hook.id),
    null,
  );
  const [removed, remove, removing] = useActionState<AccessState, FormData>(
    removeWebhook.bind(null, hook.id),
    null,
  );
  return (
    <li className="flex flex-wrap items-center justify-between gap-x-3 gap-y-1 border-t border-[var(--border)] py-2 text-sm first:border-t-0">
      <div className="min-w-0">
        <span className="chip mr-2 text-[10px]">{hook.kind === "slack" ? "Slack format" : "Signed JSON"}</span>
        <span className="font-mono text-[12.5px] text-[var(--text-2)]">{hook.url}</span>
        <span className="ml-2 text-xs text-[var(--text-3)]">
          {hook.last_status ? `last attempt: ${hook.last_status}` : "nothing sent yet"}
        </span>
      </div>
      <div className="flex items-center gap-3">
        <Note state={tested} />
        {removed && !removed.ok && <Note state={removed} />}
        <form action={test}>
          <button
            disabled={testing}
            className="text-xs text-[var(--text-3)] underline-offset-2 hover:text-[var(--text)] hover:underline disabled:opacity-50"
          >
            {testing ? "Sending…" : "Send a test"}
          </button>
        </form>
        <form action={remove}>
          <button
            disabled={removing}
            className="text-xs text-[var(--text-3)] underline-offset-2 hover:text-[var(--neg)] hover:underline disabled:opacity-50"
          >
            Remove
          </button>
        </form>
      </div>
    </li>
  );
}

/**
 * Settings → Access: read-only API tokens (for the REST API and the MCP
 * endpoint) and the addresses alerts are posted to. A new token, and a new
 * webhook's signing secret, are shown once, here, straight from the call
 * that made them.
 */
export function AccessPanel({ access }: { access: AccessSettings }) {
  const [made, create, creating] = useActionState<AccessState, FormData>(createToken, null);
  const [added, add, adding] = useActionState<AccessState, FormData>(addWebhook, null);
  const { endpoints, limits } = access;
  const tokensFull = access.tokens.length >= limits.tokens;
  const hooksFull = access.webhooks.length >= limits.webhooks;

  return (
    <section id="access" className="card mt-4 scroll-mt-24 p-5">
      <h2 className="bp-label mb-1">Access</h2>
      <p className="max-w-3xl text-[13px] leading-relaxed text-[var(--text-2)]">
        Read your numbers from your own tools. A token can read this account&apos;s results and
        nothing else; it cannot change anything, and you can revoke it at any time.
      </p>

      <h3 className="mt-5 text-[15px] font-semibold tracking-[-0.01em]">API tokens</h3>
      <dl className="mt-2 grid gap-x-4 gap-y-1 text-[13px] sm:grid-cols-[auto_1fr]">
        <dt className="text-[var(--text-3)]">REST API</dt>
        <dd className="break-all font-mono text-[12.5px] text-[var(--text-2)]">{endpoints.rest}</dd>
        <dt className="text-[var(--text-3)]">MCP endpoint (for AI assistants)</dt>
        <dd className="break-all font-mono text-[12.5px] text-[var(--text-2)]">{endpoints.mcp}</dd>
      </dl>
      <p className="mt-1.5 max-w-3xl text-xs leading-relaxed text-[var(--text-3)]">
        {endpoints.absolute ? "" : "Put your EverPresent address in front of these paths. "}
        Send the token as <span className="font-mono">Authorization: Bearer &lt;token&gt;</span>.
        Up to {limits.requests_per_minute} requests a minute per token. The MCP endpoint has not
        yet been checked against every assistant; tell your contact if yours does not connect.
      </p>

      {access.tokens.length === 0 ? (
        <p className="mt-3 text-sm text-[var(--text-2)]">No tokens yet.</p>
      ) : (
        <ul className="mt-3">
          {access.tokens.map((t) => (
            <TokenRow key={t.id} token={t} />
          ))}
        </ul>
      )}

      {made?.ok && made.token && (
        <ShownOnce
          label="Your new token"
          value={made.token}
          note="Copy it now. It is not stored in a readable form and will not be shown again."
        />
      )}

      <form action={create} className="mt-3 flex flex-wrap items-end gap-2">
        <label className="text-xs text-[var(--text-2)]">
          What the token is for
          <input
            name="name"
            required
            maxLength={80}
            placeholder="e.g. BI dashboard"
            className="field mt-1 block w-64 px-2.5 py-1.5 text-sm"
          />
        </label>
        <button
          disabled={creating || tokensFull}
          className="rounded-md bg-[var(--ink)] px-3 py-1.5 text-sm font-medium text-[var(--ink-text)] hover:bg-[var(--ink-hover)] disabled:opacity-50"
        >
          {creating ? "Creating…" : "Create token"}
        </button>
        {tokensFull ? (
          <span className="text-xs text-[var(--text-3)]">
            {limits.tokens} tokens is the limit. Revoke one to make another.
          </span>
        ) : (
          made && !made.ok && <Note state={made} />
        )}
      </form>

      <h3 className="mt-7 text-[15px] font-semibold tracking-[-0.01em]">Alert webhooks</h3>
      <p className="mt-1 max-w-3xl text-[13px] leading-relaxed text-[var(--text-2)]">
        After a run that has something to report, the alerts are posted to these addresses. Use
        the Slack format for a Slack incoming webhook (or anything else that takes a{" "}
        <span className="font-mono">text</span> field). Signed JSON posts the alerts as data with
        an <span className="font-mono">X-EverPresent-Signature</span> header: an HMAC-SHA256 of
        the body, keyed with the secret shown when you add the address. Addresses must start
        with https://.
      </p>

      {access.webhooks.length === 0 ? (
        <p className="mt-3 text-sm text-[var(--text-2)]">No webhooks yet.</p>
      ) : (
        <ul className="mt-3">
          {access.webhooks.map((h) => (
            <WebhookRow key={h.id} hook={h} />
          ))}
        </ul>
      )}

      {added?.ok && added.secret && (
        <ShownOnce
          label="Signing secret for the new webhook"
          value={added.secret}
          note="Copy it now: your receiver needs it to check the signature, and it will not be shown again."
        />
      )}

      <form action={add} className="mt-3 flex flex-wrap items-end gap-2">
        <label className="text-xs text-[var(--text-2)]">
          Address
          <input
            name="url"
            type="url"
            required
            maxLength={500}
            placeholder="https://hooks.slack.com/services/…"
            className="field mt-1 block w-80 max-w-full px-2.5 py-1.5 text-sm"
          />
        </label>
        <label className="text-xs text-[var(--text-2)]">
          Format
          <select name="kind" defaultValue="slack" className="field mt-1 block px-2.5 py-1.5 text-sm">
            <option value="slack">Slack format</option>
            <option value="json">Signed JSON</option>
          </select>
        </label>
        <button
          disabled={adding || hooksFull}
          className="rounded-md bg-[var(--ink)] px-3 py-1.5 text-sm font-medium text-[var(--ink-text)] hover:bg-[var(--ink-hover)] disabled:opacity-50"
        >
          {adding ? "Adding…" : "Add webhook"}
        </button>
        {hooksFull ? (
          <span className="text-xs text-[var(--text-3)]">
            {limits.webhooks} webhooks is the limit. Remove one to add another.
          </span>
        ) : (
          <Note state={added} />
        )}
      </form>
    </section>
  );
}
