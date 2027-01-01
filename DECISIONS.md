# Decisions of record

Spec §11.7: when the spec is ambiguous, choose the smaller interpretation and
note it here.

## M77 — Six upgrades: two each for analysis, tracking and recommendations (2027-01-01)

Asked for major upgrades to the three things the product is for. Six were
built in parallel and merged; 1,064 tests pass, every signed-in page renders
in a browser against seed data, and the five migrations (m48 to m51) run in
sequence. Nothing was run against a live provider or a real MCP client.

**Analysis**

1. **The answer reader (m48).** The opt-in utility-model pass that read each
   answer for untracked names now returns a structured reading in the same
   single call: every product the answer presents, its position counting
   untracked brands, a stance (recommended, listed, compared unfavourably,
   warned against, mentioned in passing) and the answer's top pick. Stored in
   `answer_readings`; bought once per distinct answer. The Scorecard gains
   "How you are named" (recommended / named / warned against, true position,
   coverage). It is an addition: the deterministic headline and every
   existing number are unchanged. **The reader is unvalidated**: no labelled
   set of real answers exists. The admin page shows where it and the
   detector disagree, and `scripts/reader_eval.py` scores it against a gold
   file once one is labelled. Its per-call cost estimate is raised to $0.005
   because the reply is longer. Answers read by the old extractor are read
   once more on the next reprocess.
2. **The Analysis screen.** From stored rows only: what moved the number
   (the change split by engine and question, with a "mix" term for what
   changed only because different questions were answered, each top mover
   carrying its own test); how far the number generalises (a second range
   that treats the questions as a sample, by cluster bootstrap); API against
   app (agreement on whether the brand is named, per question, forced
   answers left out); and rivals on the move. It reconciles with the
   headline exactly; tests compare the two. The API-against-app block reads
   "not enough data" until unforced answers accumulate.

**Tracking**

3. **API tokens, an MCP endpoint and alert webhooks (m49).** Read-only
   tokens per tenant (shown once, stored hashed, at most 10). `/api/v1`
   gives summary, engines, questions, recommendations, proof, runs, answers
   and citations; `POST /api/mcp` offers the same reads as eight tools.
   Every payload passes a filter that drops cost-like keys. Webhooks (Slack
   or signed JSON, at most 5) post a run's alerts; the address must be https
   and public at save and at each delivery. **The MCP endpoint is written
   from the protocol and not tested against a real client.** Any member can
   manage tokens and webhooks.
4. **Discover (m50).** What to track next, from rows already stored:
   sub-searches engines keep running, untracked names showing up on five or
   more answers and two engines, and tracked questions that have stopped
   teaching anything (candidates to pause). The client asks; the operator
   approves in admin, because a new question changes what is measured and
   what a run costs. A full plan refuses and changes nothing.

**Recommendations**

5. **Pre-flight test (m51).** Before shipping a rewrite, a client can put a
   draft beside the pages engines cited most for that question (fetched at
   test time through the public-address guard) and ask each engine they are
   measured on, with search off, four times per arm. It reports counts of
   how often the draft was cited, optionally against the current page. It
   shows whether the text wins a citation once retrieved, not whether
   engines will retrieve it; the caveat is in every result. Capped by the
   monthly limit, 5 an hour and 20 a day, cost booked as it goes and never
   shown to clients. It only runs for a client whose AI processing is
   approved, on engines that client is already measured on.
6. **The ranking learns from outcomes.** For each kind of fix, final
   outcomes with a tested control are counted across clients (counts only).
   The table's odds are a prior worth 20 outcomes; the posterior is used
   only from 8 trials and may move a score at most 2x. With no outcomes
   every score is exactly the table's. From 8 pooled outcomes a card shows
   "Fixes like this: 3 of 11 showed a proven lift at 28 days". The admin
   page has the calibration view. With two clients, one can infer the
   other's count for a kind by subtraction.

**Loose ends**

- Thresholds throughout are judgements held in named constants.
- Fixes logged before this deploy carry no recorded odds and do not teach
  the ranking.
- Not built: multi-market support, self-serve signup, shopping answers.

## M76 — The consultant findings, fixed: what is measured, what is claimed, what is proven (2027-01-01)

The owner read M75's list and said to make all the fixes, including those
that change methodology. Seven streams, merged and tested together (841
tests). Nothing here was run against a live provider. Two migrations: m46
(cut-off flag) and m47 (the `forced` variant).

**What is measured**

1. **The headline is the answer a user gets.** ChatGPT's and Perplexity's
   API answers were sent with a web search forced. The `search` variant now
   offers the tool and forces nothing, on every engine. The rotating slice
   that was the unforced probe is sent as `forced` instead: "when it
   searches, is the brand named and cited?". No new `natural` rows. A series
   break is recorded for both engines; history is not reprocessed. The
   change date is `api.plans.UNFORCED_HEADLINE_FROM` (default 2027-01-01,
   env `UNFORCED_HEADLINE_FROM`): set it to the deploy day if that is later.
2. **API engines are told the country.** The tenant's search country (`gl`
   on `aio_geo`) goes to OpenAI, Anthropic, Meta and Perplexity as the search
   tool's user location. The shape is unverified, so a 400/422 on a request
   that carried it is retried once without it and the payload says so.
   Gemini gets nothing. Every tenant created with the default has "ca"
   stored: set the right country per tenant before relying on this.
3. **A cut-off answer is asked once more** at double the cap; both calls are
   priced.
4. **A link is not a mention** (detector v3.1.0). Link targets, bare URLs and
   lowercase domain tokens are blanked before matching, so a link to
   godaddy.com no longer counts where one to hostinger.com did not. Sentiment
   reads the brand's own clause and handles negation. "Avoid X" keeps the
   mention but ranks X after every brand the answer does not reject. "Go
   Daddy" matches GoDaddy. It is still a rule-based reader with no labelled
   validation set. Reprocessing a tenant restates history at no provider
   cost; without it the trend steps at the first new run.
5. **No AI Overview shown is not "not named".** The engine row gives "shown
   on X%" and "named when shown"; the second is pooled. Ten or more searches
   in a run with none shown reads as a capture fault, not 0%.

**What a number is called**

6. **"Real change"** is tested within each question (Cochran-Mantel-Haenszel)
   at 0.0005 per look: a simulated steady brand shows a false verdict in
   about 5% of years, against nearly all before. The smallest callable change
   grows by about half.
7. **The trend chart plots the mention rate with its range.** The composite
   score's rank term counts every answer (scorer v3.1.0).
8. **Stability is a test** of whether runs differ by more than sampling
   predicts. **"Winnable now" is "still changing"**, measured across runs
   against the noise within a run, and labelled our reasoning. **Agent
   prompts say "named first"** with counts. **The AI Overview type is not
   shown**; the AI Overview card reads whether one appeared.
9. **Search likelihood is the observed search rate** per question and engine
   over 28 days (classifier v4.0.0). The no-search twin takes no part. Each
   engine goes to the card its own label says, so one engine no longer
   decides for all.

**What is claimed**

10. **"Proven" means a fix beat its control, read once, at day 28.** The
    difference between the fixed and control questions is tested with a
    bootstrap over questions; before day 28 a fix is "early signal"; no
    control caps at "improved, not proven"; overlapping fixes are flagged;
    Benjamini-Hochberg across fixes read together; the ship day is in
    neither window. The older all-history calculation is deleted.
11. **Cards say what was seen.** Found / not found is per engine and one hit
    is not found; a card resting only on Google's top 10 says so and grades
    moderate. A sub-search is "one re-asked answer (1 sample)", emerging.
    "Pages fetched for answers but not cited" counts verified answer fetches
    only (ChatGPT-User, Claude-User, Perplexity-User), three or more, and is
    emerging. Crawler cards use verified requests; where none can be
    verified the card says so and ranks low. The access audit reports a
    refused bot-name probe as inconclusive. The Brave check says "didn't
    return this page for its own URL". Unsourced phrasing in card text now
    fails the evidence guard, which also scans `engine/audit` and
    `engine/agents`.
12. **Winning pages** need three pages; only levers with a controlled test
    are steps, the rest are observations; the page detectors no longer count
    stylesheet links as sources or years as statistics.
13. **Drafts edit the page the card names** and carry the fact sheet, the
    wrong values with their engines, and the stored headings.

**The product**

14. A Drafts screen (open, copy, download); clients keep their own fact
    sheet; a read-only Settings page; the run email leads with the headline
    and the top three jobs, as text and HTML, with no dollar figures; report
    downloads follow the picked dates; phones get a grouped menu; the README
    describes the product as it is.

**Known loose ends**

- The recommendation reach (`impact.Universe`) and the daily rollup still
  count a no-Overview search as an answer.
- The PDF and workbook still plot the composite and say "picked first"; the
  Sub-questions screen still says "absent"; the Questions page shows one
  search label per question.
- Stored final fix outcomes from before this keep their old status.
- The demo tenant now shows an early signal (its fix is 14 days old), no
  site-search card and no "down" verdict on Claude: its data was tuned to the
  old rules.
- Own-page and bot-analytics citation counts include the forced slice. That
  is deliberate: they are inventories of what gets cited, and the forced
  slice is where ChatGPT's citations now mostly come from.
- Thresholds introduced here (search-rate buckets, found = 2 answers and a
  fifth, the 0.0005 level, contestability cut-offs) are judgements, named as
  constants, not calibrated on client data.
- Not built, because they are new products and not fixes: an API and MCP
  server, self-serve signup, multi-market support, a validated (labelled)
  answer reader.

## M75 — Three-consultant sweep: defects fixed, methodology questions listed (2026-12-31)

Three reviewers read the app on three lenses (is the measurement valid; does
the "what to do" layer work; the product a client touches and the market).
About 36 findings. Each one acted on here was first confirmed in the code.
Outside facts in the reviews came from search summaries, not opened pages
(most hosts are blocked from the build session), so none is used as fact
below unless the code itself shows it.

**Fixed (plain defects, no change to what is measured):**

1. **Run cost reached clients.** The client runs table had a Cost column,
   `GET /api/tenant/runs` and the run detail returned `cost_usd` and every
   cost counter, the raw answer carried its cost, and the run email printed
   "Run cost". Every tenant route now returns a run through `client_run`
   (no cost, no cost counters); the table takes `showCost` like the detail
   view; the email gives the spend alert as a percentage only.
2. **Rotation stalled.** The unforced-probe slice and the paraphrase offset
   rotated on the global run id, which steps by however many runs other
   tenants started. With ids stepping by 3, a tenant with 6, 12, 15 or 30
   questions probed the same third forever. Both now rotate on the tenant's
   own run count.
3. **"Stale" would flip tomorrow.** An undated page was stale when its
   newest year was before the current year, so on 1 January every page
   whose newest year is 2026 joined the "fix your pages" card. Stale is now
   a full year behind.
4. **Files counted as pages AI reads.** `/robots.txt`, the favicon, sitemaps
   and assets qualified for "pages AI reads but never cites". Only page
   paths do now.
5. **Unverified claims in client copy and the draft prompt.** "Enforced in
   the June and August 2026 spam updates" and "Search Engine Land's
   September 2026 experiments" are gone (no update has been tied to those
   formats; neither source was read). The note keeps the dated policy
   clarification and says the rest is our judgement. "Without
   Claude-SearchBot, Claude can't show your pages" now says "less likely",
   which is what M67 already knew.
6. **Landing page.** "Gemini (browser)" is removed (no adapter exists); the
   "four times this October" line is undated.
7. **Cut-off answers are now visible.** An answer that hits the length cap
   was stored as complete. Every parser now sets `truncated`, the result
   row keeps it (m46), and the admin run page shows the count. Nothing is
   excluded or retried yet: that is a methodology question, below.

**Not changed: each needs a decision, because it moves a number clients
see or what they are told to do.** In rough order of how much it distorts:

- ChatGPT's and Perplexity's headline is the forced-search answer; the
  unforced one (what most users get) has about a ninth of the data.
- "Named" counts a brand inside a source link and after "avoid"; a link to
  godaddy.com counts for GoDaddy while one to hostinger.com does not count
  for Hostinger (the capitalisation rule).
- A search that shows no AI Overview counts as "not named", at weight 20.
- API engines are asked with no user location, so Canadian clients are
  probably measured as US users.
- "Real change" is re-tested every run with no correction over time; a
  simulated steady brand showed a false verdict in nearly every year.
- The trend chart's visibility score uses invented weights and jumps 25
  points on one first-place mention.
- "Proven" on a fix can be awarded to noise (the control is compared by
  eye, verdicts are re-read every run for 28 days), and the Action Plan
  still shows the older proof calculation beside the new one.
- Sub-search "absent" rests on one re-asked answer; found / not-found on
  Google's top ten for the verbatim question.
- Sentiment, stability, "winnable now" and the AI Overview type are
  uncalibrated labels; "not recommended" reads as positive.
- Crawler plays count unverified (spoofable) hits; the bot table lacks
  OAI-AdsBot and has undocumented tokens; the access audit's user-agent
  test fails on any site with fake-bot protection.
- Product: clients cannot edit anything (nine "ask your contact" dead
  ends); onboarding is about ten operator steps; drafts are not kept on
  screen; no API, MCP server or scheduled export; one country, English.

## M74 — What the money bought; the twin is kept until the model changes (2026-12-07, landed after M73)

1. **Cost by kind of call.** A run's spend was booked per engine only. Each
   paid call is now also booked by what it was for (`kind_cost:<kind>`,
   `kind_n:<kind>` in the run's counts): first answer per question, persona
   answers, repeat samples, unforced probes, no-search twins, fan-out
   re-probes, captures, extraction. The admin run page shows the split. It
   exists so the next cost decision is made from a number.
2. **The no-search twin is kept until the engine changes model.** The twin
   measures what a model knows without searching, which is fixed for a model
   version, yet it was re-bought every 30 days. A twin whose serving model
   is on record is now kept while the engine's newest paid answer reports
   the same model, with `DIAGNOSIS_MAX_AGE_DAYS` (90) as the backstop for a
   provider that changes a model without renaming it. A twin with no
   serving model on record still ages out after `DIAGNOSIS_REFRESH_DAYS`.
   A model change is seen on the run that first reports it, so the twins
   are re-bought on the run after.
3. **Not built: reusing an answer that didn't search as the twin.** It
   would make the classifier compare an answer with itself, so every such
   question would read "unlikely" where two independent memory answers now
   often read "possible". That changes which fixes are prescribed, which is
   a methodology decision, not a cost fix.
## M73 — The evidence behind every recommendation is checked, graded by rule, and tied to retrieval (2026-12-17)

Asked whether the "what to do" layer rests on real knowledge of how GEO and
search work. It rested partly on sources nobody here had read: of 22 "why"
statements, 8 cited vendor tracking known only second-hand, and grades were
typed by hand on each play (the main page card said "strong" on correlational
data).

1. **Sources read at the original.** The six papers cited were downloaded
   from arXiv's public mirror and read: the SIGIR 2026 controlled study
   (2605.25517), the critical survey of 45 GEO studies (2607.14035),
   CITECHOICE (2609.15164), the brand-bias experiment (2606.17443), the
   37,000-run audit (2605.27439) and the entity-bias study (2606.21595). Each
   statement was checked against the text; four were overstated and are
   corrected (for example, the rating study supplied ratings to the model
   and did not test review sites; the controlled study measured the *first*
   citation in a simulated setting).
2. **One registry, grades by rule** (`api/evidence.py`). Every source, with
   whether and when it was read, and every claim, with its kind of support.
   A grade is derived, never typed: official needs documentation read at the
   original; strong needs a peer-reviewed controlled test plus a second read
   source; moderate is one controlled test, a mechanism the survey supports,
   or a cause measured in the client's own data; emerging is a pattern or our
   reasoning. The survey caps levers it rates lower (recency, extractable
   facts). Platform documentation not yet re-read shows as "unverified" with
   plainer wording, and weighs like moderate in the ranking.
3. **Vendor figures are gone from client copy** (Ahrefs, Otterly, Qwairy,
   Profound, Peec, Writesonic, Seer/Trustpilot, Simon Willison's Muse
   review, the Cloudflare default claim, "newer threads are cited more",
   Muse's reported mechanics, Microsoft's "recommendation poisoning"). None
   was read at a source. The card now says "The evidence:" instead of "Why
   this works:", because emerging cards say plainly that a tactic is untested.
4. **The retrieval check** (`api/retrieval_service.py`). The survey's best-
   supported conclusion is that a page absent from what an engine retrieves
   cannot be cited, and that no technique reliably gets a page retrieved. So a
   page card now says which job it is: "Get a page of yours found" (no own
   page in Google's top 10 for the question, and none among the pages answers
   cited or retrieved; graded moderate, credited 0.8) or "Rework <page> so
   engines cite it" (found, passed over; the controlled study's levers apply;
   strong). Without enough to tell, the card asks to check rankings first.
   Google's organic top 10 is kept from the SerpApi search already paid for
   (`organic_urls`, no extra cost); retrieved-but-uncited pages come from
   Claude and, where given, ChatGPT.
5. **A page job waits on its page's problem card.** A rewrite of a page that
   errors, is noindexed or states a wrong fact starts with "First: fix that".
6. **Guard** (`tests/test_evidence.py`): every card's grade and text must
   come from the registry; no unread source, vendor name from the list above,
   or unread arXiv id may appear in client-facing code; reading the docs is
   what turns "unverified" into "official".
7. **Still open.** Ten platform documentation pages (OpenAI's crawlers,
   Google's AI features and robots meta tag pages, Bing's guidelines,
   Anthropic's crawler help, Brave's crawler page, Meta's crawlers, the FTC
   review rule, Google's spam policies, Wikipedia's conflict-of-interest
   policy) could not be opened from the build session.
   Each is listed in `api/evidence.py` with its URL; reading it and setting
   `checked` is the whole job. No tactic here, including the strong one, is
   shown to work on live engines over time: the survey finds no study that
   does. The proof engine measures each fix a client ships.

## M72 — One ranked list, one card per job, a varied top, on every screen (2026-12-17)

A sweep of all 17 client screens against three tests: is the advice
actionable, varied and ranked. Found: every screen wrote its own "Priority
action" from its own logic, so screens disagreed with the ranked list
(Citations said "Pitch g2.com" where the list said to claim the profile;
Engines said "named on every question" beside a 17% rate). The list itself
said one job twice (a wrong price in answers, and the page that states it)
and, on a larger client, fifteen copies of one card.

1. **One card per job** (`_merge_jobs`, m45 `merged_into`). Plays about the
   same job fold into one card: a wrong fact AI repeats and the brand's own
   page that states it ("Correct Starter plan on /help/plans"); everything
   wrong with one page (facts, noindex, errors, not in Brave, a lost
   citation). What is wrong decides which play carries the card, never the
   score, so a card keeps its identity from run to run. The card ranks at the
   larger stake. A folded play keeps its row and status, is left out of every
   list while both are open, closes with its card (one logged fix), and
   stands alone again if the card goes away. The catch-all "fix N pages" play
   leaves out pages that have a card.
2. **Every title is an instruction.** "Claude-SearchBot hasn't visited in 30
   days" is now "Let Claude-SearchBot in: ..."; the rest likewise.
3. **A varied top** (`start_here`, mirrored in `lib/recs.ts`). The first
   picks are the biggest job in each area that carries real impact (high or
   medium), then the next biggest with at most two from one area. Areas
   usually have different owners, so these run side by side. Used by the
   Overview's "This week" (3), the Recommendations page's "Start here" (5)
   and the PDF (6). The full list stays in strict order of projected impact.
4. **Repeats fold in the list.** Past the third card of one kind, the rest
   sit in one expandable row, still ranked. Work in progress never folds.
5. **Bands follow the list as it stands.** They are set after the upsert,
   over every open card, including ones kept open from an earlier run (which
   carried stale bands), and equal scores share a band.
6. **Every screen takes its priority action from the list** (`ScreenLead`):
   the highest-ranked open recommendation whose evidence is on that screen,
   with its rank, band and a link to the card, then the next two. A screen's
   own wording shows only when nothing ranked belongs there. Fixed on the
   way: Engines' false "named on every question"; Citations' "Pitch";
   Branded questions counting answers as facts; the Action Plan saying "no
   content gaps" while the list ranked pages to build (briefs need the
   memory twin, which the Monitor plan doesn't buy); a reason repeated in the
   Overview's "Why", and three lost citations filling three of its lines.
7. **New area: "How AI describes you".** The caveat engines attach when they
   name the brand ("...but support can be slow") was on two screens and never
   ranked. It is now a play: the sentences quoted, the third-party pages
   cited beside them, ranked on the answers that say it; "emerging", "you can
   influence it". An objection is read off the half of the sentence that
   carries it (the old detector blamed "ease of use" for "easy for beginners,
   but support is slow"); two themes off the same sentences are one play.
   No study measures how fast a caveat fades, and the card says so.
8. **Not done.** Agent-task picks and persona gaps still have no play: there
   is no tactic for them that we can evidence. Questions are not yet
   clustered into shared pages; the fold covers the volume meanwhile.

## M71 — The measured models are re-pinned to what each app serves now (2026-12-17)

The pins were one to two generations old, and one was dead: `gpt-5-mini`
(Monitor's ChatGPT model) was retired on 2026-12-11.

1. **The pins.** Economy is the model the app's free tier serves, standard
   the one a paying user gets by default, premium the same unless the app has
   a dearer model for paid plans. The deployment default (the Custom plan,
   which is every tenant's default) is the standard column.

   | Engine | Economy | Standard and default | Premium |
   |---|---|---|---|
   | ChatGPT | `gpt-6-luna` (was `gpt-5-mini`) | `gpt-6.2-sol` (was `gpt-5.6-terra`) | `gpt-6.2-sol` (was `gpt-5.6-sol`) |
   | Claude | `claude-haiku-5-5` (was Haiku 4.5) | `claude-sonnet-5-5` (was Sonnet 4.6) | `claude-sonnet-5-5` |
   | Gemini | `gemini-3.5-flash-lite` (unchanged) | `gemini-4-hydrogen` (was `gemini-3.6-flash`) | `gemini-4-carbon` (was `gemini-3.1-pro-preview`) |

   Perplexity (`perplexity/sonar`) and Meta (`muse-spark-1.3`) are unchanged:
   both are still the current ids at the same prices.
2. **How the ids were checked.** The providers' docs were unreachable from
   the build session, so ids come from their own code: OpenAI's Python SDK
   model list, Anthropic's model table, Google's Gemini CLI source, and
   LiteLLM's price list for Gemini 4 and for every price (all read
   2026-12-17). Which model each app serves is from third-party reports:
   ChatGPT Free and Go on GPT-6 Luna since 2026-10-07, Plus and above on
   GPT-6.2 Sol since 2026-11-23; claude.ai on Sonnet 5.5 since 2026-09-28;
   the Gemini app's Free tier on an Auto setting that mostly serves
   Flash-Lite, with Gemini 4 Hydrogen in Flash's place since 2026-11-12.
   None of it was confirmed by a live call. **The engine check in Admin is
   the first real test**, as it was for Meta (M51).
3. **Premium stops short of the opt-in top models.** GPT-6.2 Astra
   ($8 / $40) is a picker choice on the dearest ChatGPT plans, and Opus 5.5
   as claude.ai's paid default is reported but unconfirmed. Premium measures
   what a paying user gets without choosing. Gemini 4 Carbon is the least
   certain pin: paid Gemini plans were reported on Gemini 4 Argon, Argon is
   listed as retired on 2026-12-15, and Carbon is taken as its successor
   because it carries the same price.
4. **Claude 5 needs a different request.** These models think by default and
   thinking counts toward `max_tokens`, so a 1,024 cap could return an empty
   answer. Claude 5 ids get `output_config.effort: low` (the same "fast
   default" pin as OpenAI and Gemini) and 1,024 tokens of headroom.
   `thinking` is left unset because its off switch differs per model.
   Answers can therefore run longer than on Sonnet 4.6. Older ids keep the
   old body.
5. **A Claude refusal is an error, and no fallback model is asked.** Claude 5
   can decline with HTTP 200. That, and any answer with no text, now raises
   `BilledFailure` (Claude was the one adapter M70 missed). Anthropic's
   server-side fallback is not enabled: it would record another model's
   answer as this engine's. A 4xx now carries Anthropic's message, so a wrong
   model id reads "model: <id>".
6. **The search tool version is unchanged** (`web_search_20250305`). The
   newer versions filter results with code and change the response's blocks;
   the parser is fixture-tested on the old shape and no live key was
   available to capture the new one.
7. **Gemini falls back to `gemini-3.8-flash`** (was 3.6 Flash, listed for
   retirement 2027-01-28) when a project can't call the pinned model, tagged
   in the payload as before.
8. **Utility models are not moved.** Sonnet 4.6 and Haiku 4.5 are still
   active, and they are approved per tenant in the database: changing the
   default would silently switch extraction and drafting off until each
   tenant is re-approved. Haiku 5.5 is a tenth of the price; moving to it
   means dropping `temperature` (a 400 there) and re-approving tenants.
9. **Effect on data.** Every client's series breaks at its next run; the
   model-change notice flags it. Cached memory twins from the old models are
   not reused, so the next run re-asks them once.
10. **Effect on cost** (the go/no-go cost model, three runs a week): Monitor $41 to
    $39 a month, Diagnose $263 to $239, Command $556 to $454.
11. **Guard.** `tests/test_model_pins.py` fails when a pinned model has no
    price row, when `render.yaml` and the code defaults disagree, or when a
    Claude pin carries a date suffix.

## M70 — Cost sweep: nothing is paid for twice, and every paid call is booked (2026-11-14)

A sweep for spend that buys nothing. Bugs first, then settings.

1. **Entity extraction is bought once per answer.** Reprocessing used to
   delete every untracked-mention row and call the utility model again for
   every answer of every run, and book the cost again. A result now carries
   `entities_version` (m44); one stamped with the current version keeps its
   rows. Identical answer texts share one call, a failed call is neither
   stamped nor booked, and spend on a run from an earlier month goes to the
   ledger, because the monthly cap sums runs by creation month.
2. **A billed call with no answer is booked.** A 200 with no text (out of
   output budget, a failed Perplexity run) raised a plain error and counted
   as $0. Retrievers now raise `BilledFailure` with the usage, and the
   dispatcher books it (`billed_failures` in the run's counts). A read
   timeout gets one retry instead of two: the request was sent and each
   attempt can bill.
3. **Fan-out re-probes are saved as they return**, like run answers, so a
   crash keeps the probes already paid for. They run one tier below premium:
   a presence check doesn't need the top model.
4. **The nightly crawl spends only where it must.** Archived tenants and
   tenants with no run in 30 days are left out. Own and rival pages stay
   nightly (page changes are dated from them); third-party pages are re-read
   weekly. Every page is fetched directly first and proxied only when
   refused; a Brave lookup is reused for 7 days; proxy and Brave spend is
   booked to the ledger and both switch off over the cap.
5. **Changed settings (each reverts in one line).** The unforced probe on
   Diagnose and Command covers a rotating third of the queries a run
   instead of all of them (`PAID_PLAN_PROBE_FRACTION`): every question still
   gets one a week at three runs a week. Gemini needs twice the audience
   weight for each extra sample (`COSTLY_SURFACES`), because Gemini 3 bills
   grounding per sub-query; at the default weight it takes one sample.
6. **Smaller.** The cap reservation is sized per engine (Claude bills the
   pages its search read as input). The twin cache reads `requested_model`
   from the row instead of loading the raw envelope. Mode B alternates
   between engines, so one engine's pacing wait is spent on the others, and
   its envelope names carry a nonce: a resumed run restarted its index at
   zero and overwrote the earlier captures' envelopes. CI cancels superseded
   runs, no longer runs twice for a PR from a `claude/**` branch, and caches
   the Playwright browser.

Left alone, each needing a decision rather than a fix: the launch tenants'
full persona cross-product (it is their measurement design), raw-payload
retention (deleting stored captures), and moving extraction to the Batch
API (half price, but results would arrive after the run and it can't be
verified without live calls).

## M69 — Fixes are experiments; page changes are detected; outcomes are stored (2026-11-14)

The first three steps of the learning loop. Nothing here changes the
ranking yet (M68's odds table stands); this is the record the ranking will
later learn from, and it cannot be backfilled, so it starts now.

1. **Every fix is an experiment.** "Mark done" on a recommendation asks what
   changed, where and when, and always logs an `Intervention`, with or
   without the details (the title, the page the play named, and today stand
   in). The fix snapshots what the recommendation was (kind, area, who had to
   act, evidence grade), what it predicted (the impact record at that moment)
   and what it is measured on: the questions and engines it was ranked on,
   now kept on the recommendation as `scope` (an empty list means all of
   them). "Mark shipped" on an Action Plan brief closes the question's page
   play and logs the same record. Setup items and notices are not fixes.
2. **Pages are versioned, and the differences are events.** Each crawl keeps
   a `PageSnapshot` when a page's tracked state changes (facts shown, the
   updated date, size, section headings, noindex, who is named on it), and
   moves `last_seen_at` when it doesn't, so a change is dated to the gap
   between two crawls. Only pages that loaded are versioned: a blocked fetch
   is never a change. The diff is thresholded against wobble: a quarter of
   the page and 150 words for a rewrite, a 30-day jump for a refreshed date
   (a rolling date moves a day at a time), and a check the old version
   predates is never a change. New sections on the brand's own pages are
   matched to the sub-searches it is absent from ("Now has a section for…").
3. **Rivals' pages are crawled for this alone.** Up to eight of the rivals'
   cited pages are fetched and versioned; they never get a `page_presence`
   row. A material change on one opens an experiment measured on that
   rival's mention rate, on the questions the page was cited for: someone
   else's test, read for free. They are listed apart and never counted in
   the client's own proof summary.
4. **A change nobody logged still becomes an experiment.** A material change
   on the brand's page attaches to the logged fix for that page within 14
   days either side; otherwise it opens a "detected" fix, dated halfway
   between the two crawls, tied to the open recommendation that names the
   page when there is one (which stays open: the client hasn't said it is
   done). The brand turning up on someone else's page is the brand's
   experiment; another rival turning up there is that rival's. When the
   client later marks the recommendation done, the detected fix folds into
   theirs. A change with no answers to measure it on is recorded and opens
   nothing.
5. **One scoring, whatever the fix.** `intervention_proof` now judges a fix
   on its own scope: several questions against the untouched ones; an
   engine-wide fix against the other engines; a site-wide fix before and
   after with no control, and said so. The measure follows the kind of fix:
   mention rate by default, the share of answers still stating a wrong fact
   for accuracy plays (a fall is the win), the share citing the page for
   page fixes (with the mention rate beside it). Engine changes are trimmed
   as before (M55). Each result carries the per-engine split and the days to
   effect: the first of 7, 14, 21 or 28 days at which the change passed the
   test.
6. **Outcomes are stored.** After every run `refresh_outcomes` writes one
   `FixOutcome` per fix: status, before, after, counts, lift, control, net,
   verdict, p-value, per-engine, days to effect. It is rewritten until the
   28-day after-window is full, then final: a later change to the questions
   or engines can't move a result that has been read. Outcome by kind of
   fix, engine and prediction is one join away. m43 adds the tables and the
   experiment columns.

## M68 — Recommendations: areas of work, ranked by projected impact (2026-11-14)

1. **One scale.** Every recommendation is ranked by projected impact =
   reach x gap x odds (`api/impact.py`). Reach is the audience-weighted share
   of the last 28 days of answers the issue touches, with the same engine
   weights as the headline (M57). Gap is how many of those answers leave the
   brand out, or carry the problem. Both are counted, and each card says what
   it counted ("Touches 17% of your measured answers (90 answers, every
   engine you measure); you're named in 11 of them."). Odds are a judgement:
   who has to act (own 1.0, influence 0.6, earn 0.3) x how strong the
   evidence is (official 1.0, strong 0.8, moderate 0.6, emerging 0.4) x how
   directly the fix acts. The weights sit in one table to be argued with. The
   product shows them as words on the card, never as a forecast of lift. The
   fixed per-kind priorities (accuracy 98, crawler 95, ...) are gone.
2. **Bands are relative to the list**, because the list is what gets
   triaged: the plays that open the first half of the projected impact are
   high, the next 35% medium, the rest low. A play standing on a floor (no
   measured answer shows the problem yet, such as a noindex tag on a page
   nothing has cited) is never high. Plays closed by hand take no share.
3. **Accuracy is ranked on the answers about the brand**, not on all
   answers: a wrong price reaches the buyers closest to choosing, and branded
   questions are a small part of the measured set. Severity 1.5.
   Plays about a page of the brand's own (a lost citation, a noindex tag, a
   page that errors or contradicts the fact sheet) are ranked on the answers
   that cite that page: all of them are at stake.
4. **Seven areas of work** (`CATEGORIES`), each usually with a different
   owner: website structure, website content, facts and accuracy,
   third-party mentions, reviews and ratings, community and video, listings
   and platforms. Setup items (connect logs, a model switch) change what can
   be measured, carry no projected impact, and are listed apart. Each play
   also carries who acts, the size of the job (hours, days, weeks) and when
   answers can show it (days, weeks, months, the next model version).
5. **"Get listed on these sites" is not a recommendation.** A third-party
   site becomes a play only when it was cited in at least 3 answers, in 2 or
   more runs, alongside rivals at least twice as often as alongside the
   brand; rivals' own sites never do. There is one play per site, naming the
   cited pages, how often each was cited, and (where the page was crawled)
   whether it mentions the brand. Each kind of page gets the route that
   exists (`api/source_routes.py`): a review profile to claim, a thread to
   answer, a list with a way in (and "if there is no route in, drop it"), an
   article that will not be edited to add anyone, a video nobody else can be
   put into. What the brand controls outranks what it has to be chosen for at
   the same reach, so reviews now rank above editorial lists (the reverse of
   the old fixed order) and articles rank last. The Action Plan's source
   table carries the same "what's realistic" column.
6. **One page job per question.** A search gap and a Google AI Overview gap
   on the same question are the same page, so they are one play (the old
   `::branch:aio` twin resolves itself); its sub-searches are its checklist,
   and a standalone sub-question play remains only where the brand is named
   in the answer but absent from the searches behind it. Where a page of the
   brand's is already cited, the play is "Upgrade <page>", with the
   citability gaps as steps; otherwise "Build the page". Questions engines
   answer from memory are one long-term play (`training:memory`), since no
   page changes them. Old identifiers that no longer generate resolve on the
   next regeneration; statuses set by hand are kept.
7. **Schema.** m42 adds `category`, `impact`, `effort`, `control`, `speed`
   and `targets` to `recommendations`. `priority` stays the sort key, now
   derived from the score (logarithmic, so two large scores still sort
   apart). The PDF and the workbook show area, band and what was counted.

## M67 — Googlebot gates Claude too; own pages are checked against Brave (2026-11-07)

Claude's web search runs on Brave (Anthropic's subprocessor list, March
2025; matching citations), and Brave's crawler follows Googlebot's robots
rules rather than advertising its own agent (Brave's crawler help page).
Two consequences the product now states and measures.

1. **Copy.** The access audit, the crawler plays and the recrawl line name
   Claude wherever they name Googlebot, and Brave's submit-a-URL form joins
   IndexNow and Search Console in the recrawl step.
2. **noindex is a flag.** The crawl reads a meta robots or googlebot
   noindex and the X-Robots-Tag header. Brave honours noindex, not
   robots.txt, so a cited page that carries it is gone from every index.
   Severity sits just under a fact conflict; its play is "Remove noindex
   from …" at priority 95, evidence official.
3. **Brave index check.** With `BRAVE_SEARCH_API_KEY` set, the nightly crawl
   asks Brave's Search API for each own cited page by its own URL (one
   query a second, at most 15 pages a tenant) and records true, false or
   null. False is the flag "not in Brave" and the play "Submit … to Brave"
   at priority 85; null is never a flag. Your Pages shows a Brave column
   only when a tenant has the check. Without the key nothing changes.
4. **Kept out.** The vendor's "20 to 80% in four months" and "50+
   companies" figures, and the claim that Brave shows nothing that wasn't
   submitted: Brave has its own index, submission only hurries a fetch.

## M66 — Samples follow the audience; the twin cache is a month (2026-11-06)

A Custom-plan run for a 12-question tenant cost about $12, and Claude was
36% of it for 9% of the audience: three samples of every question on an
engine that bills per web search.

1. **Samples per generic cell scale by engine family weight**
   (`samples_for_surface` in `api/engine_weights.py`). The plan's
   `samples_per_cell` is what a family at weight 20 or more gets; weight 10
   to 19 gets one fewer; below 10 gets one. Perplexity keeps the full count
   because it costs almost nothing. A tenant's weight override moves the
   samples with it. The headline's precision lives in the engines most
   people use, so the 95% range is essentially unchanged.
2. **The no-search twin refreshes every 30 days, not 7**
   (`DIAGNOSIS_REFRESH_DAYS` default). The cache already invalidates when
   the model changes, so the longer window loses nothing; the twin only
   labels a miss as a knowledge or content gap.
3. **The unforced probe is untouched.** It is the answer a real user gets
   and costs pennies.

## M65 — Text gets a hierarchy, and every action gets a button (2026-11-02)

1. **Shared pieces, not per-page styling** (`app/src/components/ui.tsx`):
   URLs render as short external links marked ↗; numbers in a sentence are
   set bold; findings are bullets with a bold lead-in and a ▲/▼/• mark by
   tone; changes are arrows through one `Delta`; each engine carries a
   monogram mark in a muted hue of its own (`EngineMark`, keyed by surface
   code or label). Licensed logos can replace the monograms in that one
   file.
2. **Add to plan.** `POST /api/tenant/recommendations` upserts a manual
   play (branch `manual`, status in progress) by the caller's stable id, so
   any action shown anywhere (a matrix gap, a target site, a wrong fact, a
   brief, an untracked rival) becomes a recommendation with one press.
   Regeneration leaves manual plays alone; there is no signal to resolve
   them. Recommendations get Start, Mark done and Dismiss wherever they are
   listed, including the Overview's This week.
3. **The per-engine play is gone.** It was templated by mode, so every
   web-searching engine said the same sentence. An engine cell is its mark,
   name, mode, figure and one fact line; the page says what to do once.
4. **Zones get headings.** Where a page moves from the pooled figure to
   per-engine, per-topic or per-page detail, a short heading says so.

## M64 — Every screen opens with what it tells you and what to do (2026-11-02)

The rule for every dashboard screen from here: the first thing on the page
answers "what is this telling me?" and "what should I do about it?", in
plain words, with the page's own numbers. Charts and tables are evidence;
the lead is the conclusion.

1. **One component, one shape.** `PageLead` (`app/src/components/page-lead.tsx`)
   takes `tells`, `act`, an optional link to where the action happens, and a
   tone (good, needs attention, neutral). Every page under `/dashboard`
   renders it directly under the nav, computed from the data the page
   already fetched. Empty states get a lead too: what will appear and when,
   and the one thing to do now.
2. **The action is a single move, chosen by priority.** Wrong facts before
   weak topics before rivals who lead you (Scorecard); broken pages before
   read-but-uncited pages (AI bots); lost citations before winnable briefs
   before target sites (Action Plan); knowledge gaps versus content gaps
   decide whether the fix is off-site or on your pages (Engines). When
   there is nothing to fix the lead says so and what to hold.
3. **A metric is a label and a number.** No screen explains what a metric
   means, how it is measured or why it matters, in prose or behind a
   disclosure; click-through rate in Google Analytics is the model. The
   detectability table on Scorecard stays as a plain table at the end. If a
   header is unclear the header is renamed, never explained. The lead has a
   hard budget: fourteen words for what it tells you, twelve for what to
   do. Data, tables, charts and buttons are all kept.
4. **No duplicate titles.** The breadcrumb names the page, so in-page h1s
   that repeated it are gone. The per-engine strip with its plays moves
   from the Overview to Engines, so the Overview has one "what to do"
   (This week) and Engines has the per-engine ones.
5. **Compare counts.** Though it is reached from Queries rather than the
   nav, Compare gets the same lead: whether the API and website answers
   agree about naming you, by a plain name match on the answer text.

## M63 — The dashboard leads with one number (2026-11-02)

The app showed five framings of "how visible am I" on its first screen and
sixteen tabs in the sidebar. The public page promises four things. This
makes the product read the way the page does, without removing a view.

1. **One headline metric.** The pooled mention rate ("named in AI answers",
   with its verdict) is the number. Composite visibility leaves the hero and
   lives in the trend panel's title as the chart's current value; the 95%
   range, audience weighting and series breaks move into a "How this number
   is measured" disclosure under the figure. Nothing is deleted; it is
   ordered.
2. **The Overview is the briefing.** Figure and verdict sentence first, then
   Why (with the "what changed" alerts folded in) beside This week, then a
   titled "The numbers behind it" section holding the engine strip, trend,
   mode stack, share of voice and movers. The four report downloads move
   from the hero to a Reports row at the end.
3. **The sidebar mirrors the promise.** Where you stand (Overview); Where
   you're missing (Engines, Queries, Citations, Your Pages); What to fix
   (Recommendations, Action Plan); Proof it worked (Visits from AI);
   Explore, collapsed, for the rest. Eight visible, eight behind Explore.
4. **Insider names go.** Answer Shape is "How engines answer", Fan-out is
   "Sub-questions", Whitespace is "Untracked rivals", AI Agents is "AI bots
   on your site", Outcome is "Visits from AI", Brand is "Branded questions".
   Routes are unchanged; only labels and the copy that named them.
5. **Before the first run, a first week, not dashes.** A new tenant sees the
   four steps from the landing page with the done ones ticked (questions
   chosen, run in progress or finished, first number, trend), read from the
   tenant counts and the latest run's status.
6. **Recommendations says where its supporting pages are** (Action Plan for
   targets and briefs, Visits from AI for proof) and folds its ranking
   method into a disclosure.

## M62 — One landing page out of two parallel rewrites (2026-11-02)

Two sessions rewrote the public page at the same time. M61's framing wins;
this merges the language work from the other branch into it and settles what
the page says.

1. **Kept from M61:** the three problems a buyer already has (analytics can't
   see it, the engines state wrong facts, it changes without notice), "What
   you get", the engines split, the agency section, "Your first month", and
   the SEO objection at the top of the FAQ, which is the one every marketing
   lead actually raises.
2. **Kept from the other rewrite:** the hero, which now leads on the shortlist
   being formed before anyone reaches the site; the price in the hero rather
   than "by invitation", because it qualifies; and "how soon do I have
   something worth showing the board", which is the question that decides a
   signup.
3. **Cut for length:** "What you get" from seven cards to five (the GA4
   outcome line folds into the proof card, the spend cap into the cost
   answer), and the FAQ from seven to five (logins moved to the engines
   section, agencies to their own section). An odd card count now spans the
   last cell so the grid has no dead corner.
4. **AI tells removed** per the house rule on plain writing: every "not X but
   Y" reveal, em dashes in body copy, "Prefer email?" and the other rhetorical
   self-questions, "built properly", and the repeated phrases ("an hour",
   "clean logged-out session"). Contractions throughout, and the three
   problem cards are deliberately different lengths.
5. **One claim to keep honest:** the closing says we come back with what the
   engines already say about you, which commits to a quick run before each
   call.

## M61 — The public page is written for the buyer (2026-11-01)

1. **Who it is for.** The landing page speaks to the people who would pay:
   the marketing lead at a brand and the agency that runs it for them. It
   names their problems (a channel their analytics cannot see, answers that
   get facts wrong, engines that change without notice) and what they get
   (share of the answer, what is wrong, what to fix, proof it worked). How
   the product does it appears only where a buyer needs it to trust a number.
2. **No figures the copy cannot stand behind.** The Ahrefs one-in-seven
   search rate and the Oct 8–15 outage detail are out of the public copy: both
   are second-hand here, and the outage already lives in the product as a dated
   series break (M50). The "$149 a month" line is out too; no price is
   published until one is decided, and the FAQ says the price is confirmed
   before anyone commits.
3. **No eyebrows, no decorative numbering, no orange outside the brand mark
   and the call to action**, as everywhere else in the product (M49).
   `SectionHead` takes a title and an optional lead; step numbers are grey.
4. **Numbering.** The landing page and waitlist (M59) shipped first from a
   parallel session; the question controls that were drafted as M59 are M60,
   and their migration is m41 (`d5e6f7a8b9c0`), re-parented after the
   waitlist's m40 so there is one migration head.

## M60 — Clients pause questions and choose personas (2026-11-01)

1. **Pause, don't delete.** A question has `active`, `paused_at` and
   `paused_by` ("client" or "admin"; m41 also adds `created_at`). Pausing
   takes it out of the next run's plan and out of the competitive numbers at
   once (`_off_score_query_texts`), so the rates stop covering it the day it
   is paused; its answers stay, listed under "Paused questions" on the
   Queries page with the date and who paused it, and the PDF says how many
   questions were paused in the period. The last active competitive
   question can't be paused: the headline needs a denominator.
2. **Set changes are dated.** Questions paused or added inside the window
   put a note on the pooled line ("2 questions paused on …; from that day
   the rates cover a different set of questions"); the first day a set
   exists is onboarding, not a change. Per-question views are unaffected.
3. **Personas per question, gated by plan.** The client ticks which
   personas a question also runs against (the generic baseline always runs).
   The worker runs the first `max_personas` personas by id, so the same rule
   decides what the client may tick: a persona outside the plan is shown
   greyed with the plan that unlocks it (`persona_access`). Overlays already
   set on a kept persona survive. Tenants without a generic baseline (legacy
   cross-product mode) get no picker.
4. **Routes.** `GET /api/tenant/query-controls`, `PATCH
   /api/tenant/queries/{id}` (`active`, `persona_segments`) for members;
   the admin PATCH gains `active`. Every change is audited.
## M59 — A public landing page and a waitlist (2026-11-01)

1. **everpresent.io is a marketing surface, not part of the themed app.** The
   landing page is black, white and EverPresent orange in both themes: the
   palette is re-declared on an `.ep-landing` wrapper in `globals.css` and
   inherited by everything inside it, so the design-system classes (`.card`,
   `.field`, `.pill`) keep working and the dashboard's light/dark toggle is
   untouched. Orange carries a button here (`.ep-cta`) — the one place it
   does, because on the public site it is the brand's own call to action
   rather than a status.
2. **The page leans on what the product does differently**, eight points, each
   one a capability with a line of proof under it: both ways of asking (API
   and a logged-out browser session), the fan-out searches behind an answer,
   evidence you can open rather than a score, before-and-after proof of a fix,
   GA4 outcomes alongside mentions, crawler access to your own site, accuracy
   findings, and per-account spend caps. Only sourced figures appear: the
   Ahrefs one-in-seven search rate (Oct 2026) and the ChatGPT Oct 8–15 link
   tagging outage, both named in the copy.
3. **Waitlist writes to Postgres** (`waitlist_signups`, m40): name, email,
   title, company, industry, plus the source and any `utm_*` tags, with a
   status of `new | contacted | invited | activated | declined`. Email is the
   identity (lowercased, unique); a resubmission updates the details, bumps a
   counter and **keeps** whatever status the row already reached, so inviting
   someone can't be undone by them filling the form again.
4. **The one public write path, so it is guarded**: field length caps before
   the database, a hidden honeypot field that answers 201 and stores nothing,
   and a per-IP hourly limit in Redis that fails open rather than losing a
   signup when Redis is down. The notification email is best effort for the
   same reason (`WAITLIST_NOTIFY_EMAILS`, falling back to the superadmin).
5. **Admin → Waitlist** lists the signups with counts per status, a note
   field, and a CSV export streamed through the app so the browser never sees
   an API token. Status changes are audited (`tenant_id` null: a prospect has
   no tenant yet).

## M58 — Answers are saved as they return; a failed run can be resumed (2026-11-01)

1. **Why.** Run #52 died when a deploy restarted the worker: Mode A saved
   its answers only after the whole batch came back, so 201 paid-for answers
   and their cost were lost, and the spend cap never saw the money.
2. **Save as you go.** Each Mode A answer is written in its own short
   transaction the moment it returns (`_persist_a_outcome`): Result row,
   citations, consulted sources, raw envelope, and the run's counts and cost
   in the same commit, serialised by a lock. The dispatcher still holds no
   connection across the batch. Phase 3 only adds the cached twins, counts
   citations from the table and sets the status; `run.cost_usd` is never
   overwritten with a total. Envelope names carry a nonce so a resumed run
   can't reuse one. Mode B already saved per capture.
3. **Planners skip what the run holds.** Both modes subtract the ok answers
   a run already has, cell by cell (`_skip_done`), with samples of one
   wording told apart by count. A fresh run has nothing to skip, so this
   costs nothing; a resumed run re-asks only the missing cells, including
   cells that errored.
4. **Resume.** `POST /admin/runs/{id}/resume` puts a failed run back to
   pending and re-queues it (refused while the tenant has a live run);
   counts carry the per-engine cost and a `resumed` count. The admin Runs
   page shows a Resume button on failed runs. A crash in Mode A still marks
   the run failed; Resume is the recovery path, not auto-retry.
5. **Pushes and runs.** A push redeploys the worker and kills a run in
   flight. The rule from here: push only when no run is in flight, and say
   so before pushing.


## M57 — The pooled headline weights engines by audience (2026-11-01)

1. **Audience weights, said out loud.** The overall mention rate, its
   unforced twin and the visibility trend now weight engine families by
   audience share: `Σ weight × rate / Σ weight` over the families the client
   measures (`api/engine_weights.py`). A family with no answers drops out of
   the denominator; weight 0 is measured and shown per engine but not
   pooled. Surfaces of one engine (ChatGPT API and web) pool their answers
   first, so measuring an engine twice doesn't double its vote. Per-engine
   rows, topics, personas and proof are unchanged (proof stays one answer,
   one vote per question).
2. **The default table is a judgement, dated and sourced**: ChatGPT 40,
   Google AI Overviews 20, Gemini 12, Google AI Mode 10, Claude 8, Copilot
   4, Perplexity 3, Meta AI 3. Anchored in Similarweb visits and StatCounter
   referrals (Sept 2026); neither panel covers Google's AI surfaces, so
   those rows are placed by judgement and the admin page says so.
3. **Per-client override** (Admin → Audience weights; `tenants.engine_weights`,
   m39). B2B software leans Claude and Perplexity; consumer brands the other
   way. Every change is dated (`engine_weights_changed_on`) and becomes a
   note on the pooled line only: the trend shows it, the alert bar withholds
   the pooled verdict across it, proof ignores it.
4. **Statistics.** The weighted rate's 95% range comes from the weighted
   variance of the family proportions (Agresti–Coull shrinkage so a 0-of-5
   cell doesn't claim zero noise); the change test is the difference of the
   two weighted rates over the root of their summed variances, with the
   usual 30-answer floor per side. The equal-weight pool is kept in the
   payload (`overall.equal`) and printed beside the headline so the two can
   be compared; the scorecard, Overview and PDF state the weights.
5. **Rates move.** For a client measuring Perplexity or Claude alongside
   ChatGPT, the headline shifts toward ChatGPT's rate the day this lands.

## M56 — Cost by engine on the admin run page (2026-11-01)

1. The worker books each call's estimated cost against its engine in
   `run.counts` (`cost:<surface>`, `reprobe_cost:<surface>` for fan-out
   re-probes) as the run goes, including SerpApi follow-up searches. The
   admin run detail (`with_cost=True`) returns `cost_by_engine`: answers and
   cost per engine with share of the run, the re-probe line split by engine,
   and whatever the counters don't attribute. The client-facing run detail
   never carries it (cost reveals the margin).
2. Runs from before the counters are summed once from the stored answers'
   envelopes and the result written back to `run.counts`
   (`cost_breakdown_source: envelopes`), so later reads cost nothing.
3. Why it was asked: a 680-answer Command run on Oct 8 cost $24.70. Gemini
   3.x bills $14 per 1,000 searches and fans out several searches per answer,
   and the run carried the old 75-probe re-probe ceiling (cut to 15 in M52).

## M55 — Week one of the October 2026 sweep (2026-10-31)

Fixes from the best-practice sweep (reports/AEO best practice sweep October
2026.md): the seven bugs, the series breaks, the engine order and the copy the
evidence contradicted. Headline rates move for existing clients: see 1 and 8.

1. **Branded questions can't leak in through import.** The brand-naming rule
   (`api.yaml_import.names_brand`: name, aliases, domains, whole word) now
   applies on YAML import as it did on the add box; explicit `branded: true`
   is kept and the import result lists what it filed (`auto_branded`). The
   GoDaddy, Smith and GreenShield seeds had leaks (e.g. "GoDaddy vs.
   Namecheap") and are corrected, so GoDaddy's headline falls. Existing
   clients: admin "Re-check branded" (`POST …/queries/recheck-branded`) flips
   stored rows and lists them; live reads re-scope at once, the daily rows
   after "Reprocess history". Not folded into reprocess, which would undo an
   admin's explicit "competitive" choice.
2. **Paraphrases rotate by run.** Sample 0 is the canonical text; extra
   samples take `pool[(r - 1 + run_id) % len]`, so a two-sample plan reaches
   every paraphrase over consecutive runs (before, the second paraphrase never
   ran). The wording asked is stored as `results.asked_text` (m38). The claim
   that pooled paraphrases make the rate "reflect the topic" is withdrawn: the
   controlled studies find rewording moves brand sets more than rerunning, so
   constraint-changing wordings become their own questions in a later step.
3. **Tenant geo reaches every SERP capture.** Missing keys are filled from
   `DEFAULT_AIO_GEO` (ca/en); AI Mode's direct-call fallback was "us".
4. **Access audit grades per crawler.** The user-agent A/B now probes
   OAI-SearchBot, PerplexityBot, Claude-SearchBot and bingbot (search class,
   "fail" on refusal) and GPTBot (training, "warn" only): since Cloudflare's
   2026-09-15 defaults, a GPTBot 403 beside a browser 200 is normal and says
   nothing about live answers. Googlebot and Meta-ExternalFetcher join the
   robots check; it is still homepage-only. JSON-LD absence is advisory
   (Ahrefs May 2026: no citation effect).
5. **Playbook order follows the evidence**: access gate → facts and
   freshness → earned → formatting. AIO 80, connect-logs 72/60, crawler
   absent 95, reviews 66, read-not-cited 62; broken-page and log plays graded
   moderate (product rationale, not a study). The sub-search plays cite the
   controlled study (arXiv 2605.25517) with the vendor data marked
   correlational. Word count is no longer a gap (r ≈ 0.04); a 250-word floor
   is. The spam check flags self-ranked list forms, not comparisons. The
   drafter writes "for a reader who wants the facts". Dated claims fixed:
   Google's spam policy change 2026-05-15 enforced June and August; "Bing
   feeds ChatGPT" is "by most accounts"; Muse markets.
6. **Engine priority by use** (Similarweb Sept 2026 visits: ChatGPT 56%,
   Gemini 25%, Claude 10%, Perplexity <1%): ChatGPT, Gemini, Google AIO,
   Claude, Google AI Mode, Perplexity, then web and Meta surfaces. Monitor
   now keeps ChatGPT, Gemini and Google AIO.
7. **Unforced probe on every question for Diagnose and Command**
   (`PlanLimits.natural_probe_fraction` = 1.0; Monitor and Custom keep the
   deployment setting). About $20–25 a month for 50 questions at 3×/week.
8. **Headline is generic answers only.** `mention_rates`, `kpi_scorecard` and
   `topic_scorecard` filter `persona_segment IN ("generic", "")`; persona
   answers stay on the Personas page. Clients without a generic cell keep all
   segments (`segment: "all"` in the payload). Rates move for every client
   that runs personas. The denominator (all answers, including those naming
   no brand) is now stated on the scorecard and in the report.
9. **Engine changes are annotated where they matter.** Series breaks added
   for 2026-10-08 and 2026-10-29 (ChatGPT web), 2026-10-15 (AI Overviews and
   AI Mode link layout) and 2026-10-28 (AI Mode ads, Canadian tenants only).
   `engine_breaks()` feeds the trend notes, alerts and proof: an alert whose
   engine changed says so, the pooled verdict is withheld while a break is in
   the window, and proof keeps each changed engine's answers only from the
   state the fix shipped in (last change before the ship date to first change
   after), reporting "confounded" when that leaves no readable lift. Dropping
   the whole engine was tried first and left nothing in a season with this
   many changes.
10. **Alerts use Holm.** The alert bar corrects across Overall plus every
    engine per call; scorecard rows keep the per-row p < 0.05 label, so the
    bar is stricter than the table on purpose.
11. **Small fixes.** Low reasoning pinned for GPT-6 as well as GPT-5; the
    schedule default and readiness hint say `0 12 * * 1,3,5` (M52); GA4's
    ChatGPT tagging gap is Oct 8–16; the cadence copy is a cost statement.
12. **Not rewritten.** Citations the sweep could not re-verify (the notes
    behind them were lost with the container) stay until checked against
    their originals: arXiv 2606.17443 and 2605.27439, Peec/Writesonic,
    Qwairy, the SEL September experiments, the 30-day churn figure, Profound's
    Muse figures, "19+ data points".

## M54 — Muse as an import-only surface; Muse steps in the Meta play (2026-10-31)

1. **`meta_muse` surface, imported captures only** (migration m37). Closes the
   gap left open in M53: Muse needs a signed-in account, so its answers come
   from a vendor that tracks it, through capture import, and are measured like
   any other answer. It's never dispatched, so it needs no key, plan slot or
   switch; readiness shows "import only" until captures arrive, then
   "imported". Captures carry no search count, so dashboards treat it like the
   browser surfaces (a cited source is the evidence it searched).
2. **"Close the gap on Muse"** fires on the same test as the Meta AI play
   (two-proportion, against other engines' unforced answers). Steps follow the
   reported Muse behaviour: get stocked by well-known retailers, grow branded
   demand, product pages readable as plain text, agentic checkout on the
   catalog. Evidence "emerging": one small study and a reported instruction
   file (WHY["muse"]).
3. **The Meta AI play gains the first two Muse steps** for brands that sell
   products, since Muse shops on the same model and most tenants won't have
   Muse imports yet.

## M53 — Meta AI: reasoning pinned low (2026-10-31)

1. **`reasoning.effort = "low"` on every Muse Spark call.** Muse Spark can't
   turn reasoning off, the API default is medium or higher, and reasoning
   tokens come out of `max_output_tokens` before the answer. Third-party
   integrations hit this at small caps (a 512-token cap with medium effort left
   3 tokens of answer). Our cap is 1,200, so unpinned calls risked cut-off
   answers that read as "brand not named". Low also matches the app: Instant
   (fast, light) is the default and Thinking is opt-in. Same pin as GPT-5.
2. **Known gap, not fixed here: Muse, the agent.** Muse (US since 2026-09-08, Singapore since
   2026-10-28, not in Canada as of 2026-10-31; muse.ai and WhatsApp) is a separate signed-in agent that browses and shops.
   Reported behaviour (Profound, Oct 2026, small sample): most product picks
   come from browsing the open web, not Meta's catalog; well-known merchants
   rank first; a named brand's own store goes to the top. The API can't reach
   it and we don't automate signed-in accounts, so it can only come in through
   capture import from a vendor that tracks it. (Done in M54.)

## M52 — Run cost: re-probe ceiling 75 → 15, 3×/week cadence (2026-10-31)

1. **Command and Custom re-probe ceiling cut from 75 to 15 per run** (same as
   Diagnose; K per prompt stays 5). Full GoDaddy runs were costing ~$15, and
   the cost model put roughly half of that on the fan-out re-probe (75 probes
   at ~$0.12, mostly Gemini grounding). Perplexity's API was ~4%, so it stays.
   The 7-day TTL still rotates coverage across the shard set, just slower.
2. **Recommended schedule is 3×/week** (`0 12 * * 1,3,5`), not daily. Daily at
   ~$15 is ~$450/month per tenant, far over the $50 default cap, so calls get
   WITHHELD mid-month and the trend gets holes. The schedule is a per-tenant
   admin setting; the demo checklist now says 3×/week.

## M51 — Meta AI as a measured engine (2026-10-30)

1. **The model, not the app.** "Meta AI (API)" (`meta_api`) calls Muse Spark,
   the model the Meta AI app serves, through the Meta Model API
   (`api.meta.ai/v1/responses`, public preview) with its `web_search` tool.
   The app can also search Facebook, Instagram and Threads posts and product
   catalogs, and the Muse shopping agent acts inside WhatsApp; neither is
   reachable by API, so labels say "API". Scraping meta.ai needs a logged-in
   account and stays out (no in-house logged-in scraping).
2. **Search offered, not forced**, like Claude and Gemini: the app decides
   when to search, and `tool_choice` on this API is undocumented. Its answer
   is already "what users see", so it gets no separate unforced probe.
3. **Built without a live call.** This session's network blocked Meta's API
   and docs, so the request and response follow the documented
   OpenAI-compatible shape (confirmed by LiteLLM's provider config and price
   list). A cited answer with no listed search step counts as one search.
   The engine check on the worker is the first real test.
4. **Model and price.** `muse-spark-1.3` on every tier, $1.25 / $4.25 per 1M
   tokens and $2.50 per 1k searches (LiteLLM, OpenRouter). Never a
   "-contributor" model: Meta trains on those prompts and answers.
5. **Meta's search crawler** (`meta-webindexer`, listed by Meta for Meta AI
   search) is now classified in AI Agents and checked in the robots audit.
6. **Play:** "Close the gap on Meta AI" fires only when Meta names the brand
   significantly less often than the other engines' unforced answers
   (two-proportion test, 30+ answers a side). Evidence graded "emerging".
7. Migration m36 adds the enum value; verified on a blank Postgres.

## M50 — ChatGPT tracking outage, Oct 8–15 (2026-10-21)

1. **A dated note, not an estimate.** ChatGPT's links went untagged from
   about 2pm Pacific on Oct 8 until a fix rolled out on Oct 15 (reported by
   Adobe's Cedric Huesler and by Profound), so GA4 filed those clicks under
   Direct, permanently. The Outcome chart greys those days and says the dip
   is missing data. The "AI referral sessions" row under each fix (web, PDF
   and workbook) says when its window includes the outage. No attempt to
   estimate the hidden visits.
2. **One list of known gaps** (`TRACKING_GAPS` in `engine/analytics/ga4.py`),
   so the next outage is a one-line addition.
3. **PDF bug found on the way:** the proof table crashed the report for any
   client with GA4 connected and a fix logged (the referrals row has no
   control), and for a fix whose question had no answers before it shipped.
   Both now render a dash (regression test added).

## M49 — Plain-language pass (2026-10-21)

1. **Copy.** Swept every page, the PDF report, recommendation reasons and
   briefing text for generated-sounding writing: "not X, it's Y" reveals,
   rhetorical questions, filler adverbs, invented labels and stacked em
   dashes. Internal terms the client never needs ("variant", "tenant",
   "shard", "forced search" unexplained) are replaced with what they mean.
   The landing page says what the product does in two short paragraphs.
2. **No uncredited figures.** A "why" line names its source (the study or
   vendor and year) or says what kind of evidence backs it. Claims the
   sources don't support were cut back to what they do say.
3. **Design.** Removed the all-caps tracked labels and most section
   eyebrows (labels are sentence case now), the status dots, decorative
   glows and blur, and the hatched row texture. Pills are 4px rectangles.
   The colour rules are unchanged: orange for the brand and good news, ink
   for bad news.
4. **Cost is admin-only.** Run and answer cost no longer shows on client
   pages; admins still see it.
5. **Phones get the client switcher.** The mobile header shows the org
   switcher the sidebar has on desktop.
6. **Bug found on the way:** the playbook builder had no fallback entry for
   the site-search and primary-source plays, so if either raised, run
   processing failed. Now a failing source keeps its last plays and the
   rest of the playbook builds (regression test added).
7. **Features left alone.** Cutting or merging pages is the owner's call;
   the candidates are listed for a decision, not removed.

## M48 — Fan-out simulator (2026-10-21)

1. **A replay, not a cartoon.** The simulator on the Fan-out page plays back a
   real answer from the latest runs: the question, the sub-searches the
   engine reported, what a re-run of each found (you / which rivals / no
   brand), and the answer (named or not, rank, rivals, cited sources). It
   teaches what fan-out is with the client's own data.
2. **No guessing.** A sub-search we never re-ran says "not re-checked yet";
   `site:` searches say whose site was searched instead of a result.
3. **Four beats** (question, split, searches, answer) with Play, Step, Reset
   and clickable step markers; transitions respect reduced motion. On phones
   it stacks vertically without the connector lines.
4. Demo client: a second question (bakery) with a mixed fan-out (one won,
   one lost to Siteforge, one open) so the demo shows all three outcomes.

## M47 — What users see, where engines check, and primary sources (2026-10-21)

From October research (Ahrefs' 66.6M-answer ChatGPT study, Oct 12; a 2026
preprint on what drives citations):

1. **"Without forced search" beside the headline.** ChatGPT and Perplexity
   are forced to search on every measured answer, but free ChatGPT searched in
   about one answer in seven in that study (free, logged-out, GPT-5.6 Luna,
   Aug–Sep 2026: a floor; Semrush put it at a third in Feb 2026, paid tiers
   near always). Their unforced probe is now a
   rate with a range and a search share, per engine and pooled. The pooled
   figure is withheld until every forced engine has unforced answers, since a
   partial pool would mislead. The headline itself is unchanged (comparable
   series). The probed third of questions now rotates per run so all
   questions get unforced answers.
2. **Bug fixed: mentions on probe and no-search answers.** Only forced-search
   answers had mentions extracted, so "named from memory" (Engines) read 0%
   for forced engines and the training diagnosis never saw the brand. All
   scores still filter to search answers. Agent picks now filter to search
   answers too (the extra variants were diluting the pick rate).
3. **Site searches.** `site:` sub-searches are counted by target: your
   domains, rivals', others. Shown on Your Pages with what was looked up, and
   a play when rivals' sites are searched at least twice as often (minimum 5).
   Branded questions are excluded (they send engines to your site by design).
4. **Research as a source type** (studies, journals, .gov/.edu, official
   statistics), with a play when it is a real share of citations (at least 3
   and 8%). The "get onto these publishers" play no longer suggests government
   or journal domains.
5. **Fix:** bad-news chips rendered white on white (`.chip` reset the ink
   pill background).

## M46 — A client report worth handing over, and a data workbook (2026-10-05)

1. **The PDF is HTML rendered by WeasyPrint.** fpdf2 drew plain text lines;
   designing a report there means hand-placing every box. The report is now a
   Jinja template (`api/report_assets/report.html`) in the Ledger design:
   Inter, navy cover, orange for the brand and good news, ink pills for bad
   news. Charts are inline SVG built in Python (static, since it's print).
2. **Same sources as the dashboard.** Every section calls the service its
   page uses (briefing, KPI scorecard, citations, own pages, fan-out, agent
   picks, playbook, proof), so the PDF never disagrees with the app. Each
   section is built separately: one failure shows an empty state, not a
   broken report.
3. **EverPresent branding only** (the user's call); no agency white-label yet.
4. **Fallback.** WeasyPrint needs Pango. Both images install it; if the
   libraries are ever missing, `build_summary_pdf` logs and sends the old
   one-page summary, so downloads and run emails never fail.
5. **Excel workbook** (`/reports/report.xlsx`): a tab per dataset, full
   lists rather than the report's top-N. Cells starting with `=` are forced
   to text so answer or page text can never run as a formula.

## M45 — Fan-out from four engines, and reprocess history (2026-10-05)

1. **Who reports their searches.** ChatGPT (the Responses API's search
   actions, now including batched `queries`), Gemini (grounding
   `webSearchQueries`), Perplexity (search `queries`) and now Claude
   (`server_tool_use` web_search blocks, previously ignored). Google AI
   Overviews, AI Mode and the browser captures don't expose their searches,
   so they have no fan-out.
2. **History catches up for free.** Processing re-reads Claude and ChatGPT
   searches from each stored raw response, and admin → "Reprocess history"
   re-runs processing over every completed run on the worker. No new answers
   are bought.

## M44 — A fictional demo client with a real playbook (2026-10-05)

1. **Northpeak**, a made-up website builder on `northpeak.example`, with four
   made-up rivals. `.example` never resolves, so nothing real is crawled,
   quoted or accused. Admin → "Build demo client" queues the build on the
   worker; rebuilding wipes only that tenant's data (not its login link).
2. **Real pipeline, seeded inputs.** The builder writes raw answers, bot
   logs, page checks, Search Console rows and one logged fix, then runs the
   normal processing and playbook. Every play is derived from data a viewer
   can open. The one shortcut: the web-search classifier needs no-search
   twin answers, so each question's class is set directly.
3. **Checked for legitimacy.** Tests assert each story beat produces its play
   (wrong $19 price traced to /help/plans, missing Claude-SearchBot,
   PerplexityBot refusals, a lost and erroring cost guide, a dead
   /old-pricing, a read-but-never-cited page, a ChatGPT model switch, a proven
   fix) and that no play gives advice the data doesn't support.
4. **Safety.** Spend cap 0 (no paid runs on a fictional brand), AI processing
   off, and the nightly page crawl skips it.
5. **Product fix found on the way.** Page "errors" on AI Agents and Your
   Pages no longer count refusals (401/403/407/429): a page blocked for one
   bot is an access problem for that bot's play, not a dead page to redirect
   or an "erroring" cited page.

## M43 — "Ledger" design: built like a finance product (2026-10-05)

1. **Replaces "Studio".** The warm paper ground, serif display and soft
   shadows read as generic AI-product styling. Ledger uses a cool neutral
   ground, white panels with crisp 1px rules and almost no shadow, tight
   corners (10px panels, 6px controls) and a deep navy sidebar that stays
   dark in both themes.
2. **Type.** Inter (self-hosted, OFL) everywhere with tabular figures; the
   serif is gone. Labels and table heads are small uppercase with tracking,
   as on a statement. Dates read "Oct 4, 2026".
3. **Overview hero.** A balance-style card: the mention rate as the big
   figure, its range, a status pill (gaining, losing, holding steady,
   building baseline) and an area sparkline of the visibility score, with a
   stat strip under it. Status pills follow the existing colour rule:
   orange for good news, ink for bad, grey otherwise.
4. The sample-size planner no longer prints a multiplier for an engine with
   under 10 answers per half window ("too few answers to plan yet").

## M42 — Dashboard reads split by page (2026-10-04)

1. `api/dashboards_service.py` (about 2,700 lines) is now the package
   `api/dashboards/`, one module per page: common, overview, citations,
   engines, fanout, brand, measurement, outcome, action_plan, queries.
2. **A pure move.** Every function and constant was moved verbatim (checked
   mechanically against the old file); no behaviour changed. The module
   graph has no cycles.
3. **Old imports keep working.** `api.dashboards_service` re-exports every
   name, private helpers included, so other services and tests are
   untouched. New code should import from `api.dashboards.<page>`.

## M41 — Signed-in pages in CI, and an honest "API down" state (2026-10-04)

1. **Every signed-in page in CI.** Job `signed-in-pages` migrates a SQLite
   database, seeds the GoDaddy config with nine synthetic runs (processed
   normally, plus one logged fix), strips Clerk from the throwaway checkout
   (`scripts/e2e/strip_clerk.py`), and serves the API with the auth
   dependency overridden (`scripts/e2e/serve_api.py`). Playwright then loads
   all 16 dashboard pages and both admin pages, failing on HTTP errors,
   browser exceptions, error text or the "no organization" state.
2. **Production code is untouched.** The bypass exists only in scripts/e2e
   and only runs in that job. The strip script stops the job if Clerk is
   still imported anywhere, so a new Clerk call can't slip through untested.
3. **Found while building it:** with the API unreachable, pages fell back to
   empty states ("No scorecard yet") that read like "no data". Dashboard and
   admin layouts now check API health once per page and show an "Offline"
   banner, and the test fails on it.

## M40 — Vendor capture import (2026-10-04)

1. **We import signed-in answers; we don't log in.** Automating signed-in
   consumer accounts breaks those services' terms, so signed-in (and any
   other outside) captures come from a vendor as JSON. Admin uploads the
   file; each import becomes a run with trigger "import" and is processed
   like our own: mentions, citations, accuracy, sponsored units.
2. **Format.** `{source, captures: [{surface, query, answer_html | answer,
   citations, captured_at, logged_in, model, persona, location}]}`. HTML is
   preferred because ads are cut from it before counting. The capture date
   becomes the result date, so imports land on the right day in trends.
3. **Safety.** Superadmin only, 25 MB and 5,000 captures per file, known
   surface codes only, http(s) citations only, no future dates (10 minutes
   of clock slack), no empty answers. One bad capture rejects the whole
   file, so nothing half-imports.
4. **Idempotent.** A capture with the same surface, query and answer text
   already on file is skipped, and a file with nothing new leaves no run.

## M39 — Ads kept out of organic visibility (2026-10-04, migration m35)

1. **Cut before counting.** Every browser capture goes through
   `split_sponsored_html` before text and links are extracted: a block
   marked as an ad by its attributes, or the smallest block (up to four
   levels) holding both a standalone "Sponsored"/"Ad" label and a link, is
   removed. Prose that uses the word "sponsored" is never cut. So a paid
   unit can't add a mention, a citation or share of voice.
2. **Stored apart.** Units go to `sponsored_units` (regenerated on
   reprocess): from captured answer HTML, the AI Overview block, and the ad
   blocks SerpApi returns for AI Mode. Each is attributed to the brand or a
   competitor by name or domain, else to its own domain.
3. **Reported apart.** Engines shows the share of answers that came with
   an ad, per engine, and each advertiser's share of units, with the
   brand's share called out.
4. **Old captures** keep their stored text; only new captures are cut.
   Browser engines run signed out, so this is what a logged-out visitor sees.

## M38 — Proof of results (2026-10-04)

1. **Equal windows, one control each.** Each logged fix is compared over the
   same number of days before and after its ship date (up to 28; the ship
   day itself is excluded), and each signal against its own control: answers
   on untouched non-branded questions, and every other page for page counts.
2. **Only the answer change is called real.** Mentions get the
   two-proportion test plus a difference-in-differences against the control.
   Bot reads and Search Console/Bing AI impressions are directional counts
   ("up vs control" needs a 20-point gap over the control's % change). GA4
   AI referrals are sitewide and labelled context, never proof.
3. **Statuses.** Measuring (under 7 days after), real lift, early signal
   (page counts up, answers not yet), no change, down. A fix with no answers
   before it says there's no baseline instead of inventing one, and a page
   that only appears in the data after the fix reads "no baseline", not "new".
4. **Where.** Top of Outcome, shown even before GA4 is connected.

## M37 — Agent picks (2026-10-04)

1. **Being chosen, not just named.** Queries tagged `corpus: agent_task`
   ("register a domain for my bakery") or `corpus: agent_code` ("write a
   script that registers a domain") are measured for which tracked brand the
   answer names first (mention rank 1). The rate reads against every answer,
   with a 95% range; answers that pick no tracked brand count as "no pick".
2. **No new schema.** The prompt type rides on the existing corpus tag, so
   configs and imports work unchanged. Agent prompts were later taken out of
   the competitive numbers (commit 9cc92dd, 2026-10-06; see M47) and scored
   as their own category.
3. **GoDaddy seed** gains three task and two coding prompts (generic
   persona only, to keep the cost small).
4. **Briefing.** When the top rival's first-pick rate sits above the top of
   the brand's range, the briefing lists it ahead of softer reasons.

## M36 — Draft a config from a domain (2026-10-04)

1. **Draft, never import.** Admin "Draft" reads the brand's homepage (public
   addresses only, every redirect hop) and asks the draft model for a config
   in the import format. The draft must pass the same schema as an import,
   then lands in the paste box for a person to edit. Importing stays a
   separate click.
2. **What a draft leaves out.** No brand facts: a wrong fact read off a
   marketing page would raise false accuracy alerts on every run. No engine
   switches: a draft never turns surfaces on or off. The geo is set from the
   request, and the drafted domain is always the first brand domain.
3. **Checks on the draft.** It warns when there's no generic baseline
   persona and when a category question names the brand (that would inflate
   the mention rate).
4. **Cost and abuse.** Superadmin only, booked in the spend ledger as
   `config_draft`, held to the monthly cap and 10 drafts an hour per tenant.
   Homepage text is treated as data in the prompt and can only shape a draft
   that a person reads.

## M35 — Weekly briefing and leaner navigation (2026-10-04)

1. **Briefing on the Overview.** Three answers on one screen: are we winning
   (mention rate, range, real-change test, top rival by share of voice), why
   (top alerts, a model switch, memory-vs-search gaps, the top objection) and
   this week (the top three open plays, strategy excluded). It only composes
   existing reads, so it can't disagree with the pages it summarises. When
   the change test lacks data, it says so instead of claiming "no change".
2. **Navigation.** Three groups for the weekly loop (Overview, Visibility,
   Act). Brand, Personas, Fan-out, Whitespace, Action Plan and Runs move into
   a collapsed "More" group that opens when one of them is the current page.
   No page was removed, and no URL changed.

## M34 — Demo-proofing: engine check, honest copy, sample-size planner (2026-10-04)

1. **Engine smoke test.** Admin "Test every engine" makes one short live call
   per enabled engine through the real adapters (cents, recorded in the spend
   ledger) and checks the parts dashboards depend on: answer text, sources or
   searches, served model. The newest check feeds the readiness table, so a
   bad key, a missing browser or a changed response format shows before a run.
   Common failures are explained in plain words.
2. **No unverified figures in product copy.** Industry numbers circulate
   second-hand; the playbook, briefs and page intros now name the kind of
   evidence (official guidance, controlled study, vendor tracking) instead of
   quoting figures we couldn't check against the original source.
3. **Sample-size planner.** The headline change test compares the halves of a
   fixed 28-day window, so waiting longer doesn't help a thin engine; the
   answers per two weeks must grow. Per engine: answers per half-window, the
   answers a 10-point change needs (two-sided 5%, 80% power), the smallest
   change detectable now, and how many times more data is needed.

## M33 — Answer shape, memory vs search, your pages, first-party data (2026-10-04)

Driven by the October research ("Future proofing AEO beyond citations"):
newer ChatGPT models search less and cite fewer third-party sites, but still
cite, mostly the brand's own pages, with inline brand links since May 2026.
Citation counts are the wrong scoreboard, so:

1. **Every answer records its shape.** The served model (from the API
   response), signed-in state for web captures, and per-citation link kind
   (inline brand link vs source chip; inline = brand name linking the
   homepage). Observed model switches become series notes and a playbook card.
2. **Memory vs search is a headline split**, from the existing no-search twin
   plus unforced probes, with 95% ranges. Themes/objections come from stored
   mention sentences that name the brand (deterministic lexicon, no LLM spend).
3. **Your Pages** audits the brand's own cited pages: crawl status, update
   date, fact-sheet conflicts (crawler checks visible text), AI bot reads.
   A 403 to our checker while AI bots read the page is "blocks our checker",
   not "unreachable".
4. **First-party data is imported as CSV** (Search Console, Bing, Merchant
   Center, Cloudflare, GA4) with name-based column mapping; re-imports replace
   cells. Only Cloudflare/GA4 have usable APIs today; connectors can follow.

## M32 — October sweep hardening (2026-10-03)

1. **Log input is hostile by default.** Anyone can make a request to a
   tenant's site with a bot user agent, so every parsed field is bounded:
   control characters are stripped from paths, statuses outside 100–599
   become 0, bad timestamps are skipped, lines over 16 KB are dropped
   without being buffered, and every regex is bounded and non-overlapping.
2. **Uploads stream in linear time and bounded memory**, with parsing and
   database work in a worker thread so one upload can't stall the API.
   Cells are written with INSERT … ON CONFLICT DO UPDATE, so concurrent
   pushes add up exactly. Uploads still add (that's how log drains work);
   the response lists days that already had data so a re-upload is visible.
3. **Push tokens are stored as SHA-256 digests** (m32 hashes existing ones).
4. **Crawler feature checks read only visible text** (no scripts/styles) and
   every pattern is bounded; the worst hostile page went from minutes to ~1 s.
5. **Playbook stability.** Each play source runs in a savepoint; a source
   that fails, or has only stale data, leaves its existing plays untouched.
   Lost-citation plays stay open until the page is cited again. One play
   per wrong fact. Only refusals (401/403/429/5xx) count as a bot blocked.
6. **(tenant_id, gap_ref) is unique** on recommendations.

## M30–M31 — Agent Analytics and the evidence-graded playbook (2026-10-03)

1. **Recommendations follow the 2026 evidence order.** Controlled studies
   (252k-trial factorial test; CITECHOICE causal replay) show retrieval
   (sub-query coverage) and explicit facts (prices, dates, ratings) change
   whether a page is cited; formatting only shifts credit among retrieved
   pages. Briefs, the citability diff and the playbook rank plays that way,
   and every play carries an evidence grade (official / strong / moderate /
   emerging) and a one-line source statement.
2. **A query is a gap when the brand is named on fewer than a third of the
   engines**, not only when it is named on none: missing on 8 of 9 engines is
   not a win. Text names the engines on each side.
3. **Similar plays are grouped** (one per query for sub-questions, one for
   dead pages, one for read-not-cited pages) so the list stays workable.
4. **Engine-specific advice.** ChatGPT's August 2026 shift to in-site
   searches (Reddit citations down ~86%) makes help/docs/pricing pages the
   ChatGPT play; community plays are scoped to Google and Perplexity.
5. **A failing signal never blocks the rest.** Each play source is isolated
   and logged on failure; run processing never fails on recommendations.
6. **Lost-citation diffs use normalized brand URLs** and skip redirect
   wrappers (Gemini grounding links), which can't be refreshed as pages.

## M26–M29 — measurement credibility (2026-10-01)

Driven by the Sept 2026 AEO research (repeated-sampling studies, API-vs-UI
divergence, Perplexity's API change, Google's spam policy).

1. **Mention rate is the headline, with a 95% Wilson range.** Pooled over the
   window (default 28 days) from every ok search answer to a competitive query,
   per engine and overall. A change is called only when the window's two halves
   differ at p < 0.05 with 30+ answers a side. Answer Share and average position
   stay, labelled "directional": brand order rarely repeats run to run.
2. **Repeated sampling on generic cells only** (Monitor 1, Diagnose 2,
   Command/Custom 3 samples per run), rotating through `queries.paraphrases`.
   Results keep the canonical `query_text`; the envelope records the wording
   asked. Persona cells and Mode B stay at 1 (cost). Recommended cadence is
   3×/week rather than daily: it keeps a Diagnose client under its cap; daily
   would detect changes about a third smaller (M55 corrects the earlier
   "more samples per dollar" wording, which read as a signal claim).
3. **Perplexity on the Agent API** (`/v1/agent`, `perplexity/sonar`, forced
   web_search) since Sonar chat completions retired on 2026-09-27. Presets are
   avoided because they resolve to OpenAI models; `sonar-pro` has no Agent slug.
   One fallback to the legacy endpoint on a 400/404/405/422, tagged in the
   payload. The Overview flags trends that span the switch.
4. **Google AI Mode via SerpApi** (`engine=google_ai_mode`), per query and
   location like AI Overviews. Empty captures are errors, never "absent".
   Kept behind the provider module because Google v. SerpApi is unresolved.
5. **Contestability = churn in the set of brands named**, not answer-text
   churn (text changes nearly every run, so the old measure called everything
   volatile).
6. **Spam-policy guard on content advice.** Briefs for "best/top/vs/
   alternatives" queries carry a warning and point to earned third-party
   placement; the drafting prompt refuses self-ranked lists.
7. **Gemini on 3.x** (economy 3.5 Flash-Lite, standard 3.6 Flash, premium
   3.1 Pro preview). 2.5 Pro is deprecated for 2026-10-16 and already refuses
   new users; Gemini 4 "Argon" (announced 2026-09-30) reached general availability
   on 2026-10-13 (API; AI Mode for paid tiers); not pinned yet.
   Gemini 3 takes `thinkingLevel: low` (never with thinkingBudget). A retired
   or unavailable model falls back once to `gemini-3.6-flash`, tagged in the
   payload. Prices are third-party figures, the higher list price used.

## M25c — fan-out close the loop (2026-09-30)

1. **Brief only for a measured miss.** The service refuses any shard that
   wasn't re-probed or where the brand was present — no brief is ever built on
   an unresolved guess. The button shows on HIGH rows (the spec's worklist);
   the service would also accept a MED miss if a caller asks.
2. **Same governance as the accuracy drafts:** ai_processing_approved + the
   draft model on the tenant allowlist + a key, else 409 with the reason. The
   shared call-and-upsert step moved into one helper (`content_service._draft`).
3. **Context comes from the re-probe answer itself**: the winners, how the
   answer framed them (mention-detector snippets) and the domains it cited.
   The prompt asks for [placeholders] instead of invented facts or prices.
4. **One draft per shard text, not per row** (`source_ref = shard:<shard_norm>`,
   `source_kind = fanout`): the same shard recurs every run under a new row
   id, and regenerating replaces rather than piles up.
5. **Trend = latest distinct re-probe vs the one before it.** Only original
   measurements (`probe_status=ok`) are data points; carried copies aren't, so
   a shard can't "trend" against itself. With the 7-day TTL a shard gets a new
   data point about weekly. A first measurement has no trend (null).

## M25b — fan-out re-probe (2026-09-30)

1. **K settled from a cost model, lower than the spec's 5 / 12.** Per-probe
   estimates from `engine/costs.py` at each plan's model tier: an OpenAI probe
   is ~$0.02 (economy) to ~$0.07 (premium); a Gemini probe is ~$0.14 at every
   tier, because grounding bills $35/1k *per sub-query* and a probe fans out
   again (~4 queries). Most shards are Gemini-issued, so the blended cost is
   ~$0.11–0.13/probe. Target: re-probe spend ≈10% of the plan price at one run
   a day.
   | Plan | K / prompt | Ceiling / run | ~Max probes / mo | ~Max spend / mo |
   |---|---|---|---|---|
   | Monitor ($149) | 0 (map only) | 0 | 0 | $0 |
   | Diagnose ($549) | 2 | 15 | 450 | ~$50 |
   | Command ($2,900) | 5 | 75 | 2,250 | ~$290 |
   | Custom | 5 | 75 | — | spend cap governs |
   (Superseded by M52: Command and Custom ceilings are now 15.)
   Everything still runs through `monthly_spend_cap_usd` (default $50), so a
   Diagnose tenant needs its cap raised to use the full re-probe allowance.
2. **7-day freshness TTL** (`FANOUT_REPROBE_TTL_DAYS`). A shard re-probed within
   the TTL carries its presence forward (`probe_status=carried`) instead of
   being re-bought, so the per-run ceiling rotates coverage across the whole
   shard set week to week. Same idea as the diagnosis-twin cache.
3. **Probe on the cheapest engine that issued the shard** (OpenAI before
   Gemini), never on an engine that didn't issue it — presence is measured
   where the contest happened. One probe per shard, baseline persona.
4. **Winner attribution reuses the mention detector** (spec open question 2):
   present = the answer names you or cites an owned domain; a competitor "won"
   the shard on the same test.
5. **Shard probes write a `Result(variant="shard")` but NO Mention/Citation
   rows.** Presence lives on `FanoutShard`, so no mention or citation read —
   even one that filters only by tenant — can count a probe. Tighter than the
   spec's "run through the existing extraction", same classifier.
6. **HIGH no longer requires reach ≥ 2.** Only Gemini and OpenAI expose
   fan-out, and an exact shard match across both is rare, so the spec's gate
   would leave HIGH near-empty. HIGH = absent + a competitor won; MED = absent,
   no tracked winner; LOW = present. Reach orders shards within a band.
   Unresolved shards get no priority at all — no claim without a measurement.
7. **No "grounded" source.** §2 established that no engine maps sources to a
   shard, so the only honest sources are `reprobed` and `unresolved`.
8. **Re-probe is its own RQ job** (`worker.jobs.run_fanout_reprobe`), enqueued
   by `_finalize_run` once the run is final: no nested event loop, no DB
   connection held during provider calls, and a probe failure never touches
   the run's status. Drops are stamped per shard (`dropped_k`,
   `dropped_ceiling`, `withheld_cap`, `error`) and counted on the run.
9. **Deferred:** audience-weighted composite (spec open question 3) — its own
   small milestone; M25c (corrective brief per HIGH miss, trend deltas).

## M6 (2026-07-13)

1. **AIO CLASSIFIER IS UNCALIBRATED — §12.1 remains open.** The rule-based
   classifier ships as `v3.0.0-uncalibrated` with provisional thresholds
   (top-of-page + expanded/≥1200 chars → aio_dominant; top → aio_plus_organic;
   below organic → organic_dominant). Neil's 40 labeled seed queries have not
   been provided. `tests/test_aio_calibration.py` activates automatically the
   moment `seeds/aio_labels.yaml` exists (format:
   `seeds/aio_labels.example.yaml`; target ≥80% agreement). After calibrating,
   drop the `-uncalibrated` suffix and reprocess via the admin endpoint.
2. **AIO capture is per (query, geo), no persona** — a SERP takes no system
   prompt. Result rows use persona_name "(serp)"; per-tenant geolocation
   lives in `tenants.aio_geo` (gl/hl, optional lat/lng), defaulting to
   Canada/English.
3. **SerpAPI fallback is built, not just designed** (§6.3 names it): set
   `GOOGLE_AIO_PROVIDER=serpapi` + `SERPAPI_KEY` if direct capture proves
   non-viable from the VPS IP — the likeliest of all surfaces to be blocked.
   Both providers produce the same outcome shape and classifier input.
4. **AIO fields upsert onto the query's existing classification row(s)**
   (§5.1 keeps one classifications table); queries measured only by AIO get
   a row keyed to the google_aio surface with an empty web bucket. The AIO
   dimension never collapses into web-search-likelihood (§5.2).
5. **Recommendation matrix (§6.4):** gaps are active queries whose latest
   answers never mention the brand; branch by classification (very_likely/
   likely → web_search; unlikely → training; "possible" gets no prescription).
   The AIO branch triggers independently when the Overview is dominant/
   present and cites none of the brand's domains. `branch` is an extra column
   beyond the spec's four. Regeneration is idempotent: human done/dismissed
   survive, closed gaps auto-resolve, reopened gaps come back.

## M5 (2026-07-13)

1. **Schedules store cron only.** §5.1 lists surface_set/mode_set on
   run_schedules; the smaller interpretation resolves surfaces and modes from
   the tenant's live config + governance at fire time, so a schedule can
   never dispatch something the admin panel says is off. One schedule per
   tenant.
2. **Scheduler is a tiny loop service,** not rq-scheduler: a 30-second tick
   over `run_schedules` (croniter), firing through the same `trigger_run`
   service the admin button uses. New/re-enabled schedules arm without firing
   retroactively. The nightly BigQuery mirror is enqueued by the same tick
   (first tick past MIRROR_HOUR_UTC each day).
3. **Notifications are SMTP,** provider-agnostic, with the summary PDF and
   per-run results CSV attached. Unset SMTP host = skipped, never crashed;
   notification failure never fails a run. The §9 80%-cap alert rides the
   completion email as a SPEND ALERT block (plus the existing admin-UI
   indicator).
4. **BigQuery mirror without the Google SDK:** service-account JWT grant via
   PyJWT + the REST API (create-if-missing v3-suffixed tables, insertAll with
   insertIds). Metadata only — raw_uri and payloads never enter the
   warehouse. Watermarks in `mirror_state` make it idempotent; streaming
   inserts + insertIds make retries safe. Nothing client-facing reads
   BigQuery.
5. **Perplexity adapter reuses the shared extractor** (stdlib HTML→text+links
   moved to `engine/retrievers/html_extract.py`); adapters differ only in
   selectors files and skip-host lists. Mode B dispatch is a per-surface
   registry with per-surface rate limits.

## M4 (2026-07-13)

1. **Mode B volume: one cell per (query, surface) on the first persona.**
   §6.2's fresh-session pattern is "per query"; the full query×persona matrix
   through a browser at 4/min would take hours per run. The smaller
   interpretation keeps scrape volume at corpus size — the fidelity
   comparison per query, which is what the Queries screen shows. Widening to
   the full matrix is a one-line change in `_run_mode_b` if wanted.
2. **Persona framing + query as ONE opening message.** "Pastes the framing
   as the opening message, submits the query" could read as two turns; one
   combined message halves latency and avoids the model replying to the
   framing itself. `build_opening_message` is the single place to change.
3. **A chains into B; the last job finalizes.** One run row spans both modes.
   Rather than coordinate two workers racing on the same row, the Mode A job
   enqueues Mode B when web surfaces are eligible and only the final job sets
   the terminal status and runs processing. A hard A-failure (missing
   OPENAI_API_KEY) finalizes as failed without scraping.
4. **Logged-out ChatGPT.** The adapter drives chatgpt.com without an account
   (dismissing the stay-logged-out interstitials): cleanest fit for the
   no-memory rule and no credential store needed yet (§9's separate
   credential store comes when a surface requires login). Datacenter-IP
   blocking is an operational risk; failures land as error-status results,
   and selectors live in `chatgpt_web_selectors.py` for five-minute fixes.
5. **No nosearch twin and no spend cap for Mode B.** A consumer UI can't
   disable retrieval, so classification stays an API-surface concern; B costs
   no tokens and is rate-limited (default 4/min) instead of cap-checked.

## M3 (2026-07-12)

1. **v3-NATIVE PROCESSING, NOT A v1 PORT — owner-directed exception to
   §11.4.** The spec requires porting the Query Intelligence classifier,
   mention detection, and visibility scoring verbatim from v1 with their
   regression sets. No v1 source exists in this session's repos (re-verified
   before M3 started: Everpresent had only v3 work; gtdt contains an
   unrelated GTD-app spec). The blocker was raised at the M0, M2 gates; Neil
   directed "Build M3" with that knowledge, which is read as authorization to
   implement fresh. Consequences:
   - `engine/processing/` (mentions, classify, scoring, citations) is new
     code, versioned `v3.0.0`, with `tests/test_mentions.py`,
     `test_classify.py`, `test_scoring.py` as the NEW golden regression set.
   - If the v1 source surfaces: port it, run both regression sets, bump the
     version strings, and reprocess history via
     `POST /api/admin/runs/{id}/process` (processing is idempotent by
     design for exactly this).
2. **Classifier buckets.** `very_likely / likely / possible / unlikely`, from
   three signals: web_search tool calls, citation count, and token-level
   divergence between the search-enabled and search-disabled answers
   (threshold 0.45). One nosearch twin per (query, surface) per run, on the
   first persona — cost is +1 call per query, not ×2 the whole matrix.
3. **Scoring formula.** score = 100·(0.60·mention_rate + 0.25·mean(1/rank) +
   0.15·own-domain citation rate) per (surface, segment, day); competitors
   scored symmetrically. Share of voice = entity mention counts over 30 days.
4. **Sentiment is a window lexicon,** not an LLM call — deliberately, to keep
   M3 rule-based and CI-deterministic. Upgrading to Haiku via the §4 router
   is the designed next step once a tenant approves utility models; the §4
   router itself ships when its first real caller does.
5. **Rollups recompute whole days** (all runs of that tenant-day), so
   repeated same-day runs never double-count, and `visibility_daily` stays
   append-free/idempotent.

## M2 (2026-07-12)

1. **Results snapshot config by value.** YAML re-import replaces persona and
   query rows wholesale (M1.3), so `results` stores `query_text`,
   `persona_name`, and `persona_segment` copies; `query_id`/`persona_id`
   remain as unconstrained integers for convenience, not FKs.
2. **Cost figures are estimates.** `engine/costs.py` holds a static price
   table (documented as estimates for cap enforcement and reporting, not
   billing truth). The pre-dispatch cap check can overshoot by at most the
   concurrency limit's worth of in-flight calls, since a call's actual cost
   is only known after it returns.
3. **Spend-cap alert at 80% is a UI indicator for now** (admin runs page);
   push notifications belong to M5's notifications work.
4. **Search-disabled dual-query variant is built but not dispatched.** The
   retriever supports `web_search=False` (`build_request_body`); the run
   matrix dispatches only the search-enabled call until the M3 classifier
   consumes the diff, keeping M2 spend at one call per cell.
5. **Raw envelopes, not bare payloads.** Object storage holds a JSON envelope
   (request context + full provider response + parsed text) at a
   `RAW_STORAGE_DIR`-relative URI, so the volume can move without rewriting
   rows and the raw viewer needs no re-parsing.
6. **`citations.source_category` stays empty until M3** processing lands its
   rule-based categorization against tenant brand/competitor domains.

## M1 (2026-07-12)

1. **One branch, not branch-per-milestone.** §11.1 says a branch per
   milestone; this session's operating constraints designate a single branch
   (`claude/everpresent-v3-rebuild-wy4ybi`) and forbid pushing elsewhere. All
   milestones land there sequentially, gates still apply.
2. **Alembic from M1.** Schema is now migration-managed (`alembic upgrade
   head` runs in the deploy script before the stack comes up). The app never
   `create_all`s in prod; tests still build their in-memory sqlite schema
   directly. If an M0-era deploy ever ran `create_all` on a real database,
   drop that database before the first M1 deploy — there was no data.
3. **Seed YAMLs are placeholders.** The real v1 Smith/Greenshield YAML
   configs are not in this session (same gap as DECISIONS M0.2). `seeds/*.yaml`
   carry clearly-marked starter corpora so the M1 gate is demonstrable; the
   importer is replace-semantics, so re-importing the real files from the
   admin panel swaps them wholesale. Greenshield's `early_retirees` persona
   segment is included per §7.1.
4. **Seed never clobbers.** `api.seed` imports a tenant's YAML only when
   creating that tenant; existing tenants are left untouched on every
   subsequent deploy. Config changes after that go through the admin panel.
5. **Clerk org linking is manual.** The admin page takes a pasted `org_…` id
   rather than creating orgs via the Clerk API — smaller interpretation, and
   org creation/invites stay in Clerk's dashboard where invite flows already
   work. Membership rows mirror the org claim lazily on first request.
6. **Governance validation at the API layer.** `approved_utility_models` must
   be a subset of `RUNTIME_LLM_ALLOWLIST`; the policy guard test also scans
   `api/**` — it caught a code comment naming the forbidden tier during
   development, which is exactly the intended behavior.

## M0 (2026-07-12)

1. **Repo naming.** The spec calls the repo `everpresent-v3`; the GitHub repo
   this session is scoped to is `neilbearse-droid/Everpresent` (empty at
   start). The monorepo lives there — contents match the spec layout
   (`app/`, `api/`, `engine/`, `infra/`, plus `worker/` split out for the RQ
   entrypoints).
2. **No v1 code in reach.** The spec says to port the Query Intelligence
   classifier, mention detection, and scoring verbatim from v1 with their
   regression sets, but no v1 codebase exists in this session's repos
   (`Everpresent` had zero commits; `gtdt` is a stub). **Blocker for M3, not
   M0–M2:** Neil needs to add the v1 source (or its repo) before M3 starts.
   Per §11.4 this will not be silently reimplemented.
3. **Superadmin lives on `users.is_superadmin`.** §5.1 lists `superadmin` as a
   membership role, but memberships are per-tenant and the superadmin is
   cross-tenant. A boolean on the user row is the smaller interpretation;
   membership roles stay `owner|member`.
4. **Seed-then-link auth.** The seed creates the superadmin user by email
   (`SUPERADMIN_EMAIL`); the Clerk user id is linked on first authenticated
   request (email fetched once from the Clerk backend API, since default
   session tokens don't carry email and custom JWT templates would couple us
   to Clerk config).
5. **`create_all` now, migrations at M1.** No data exists at M0, so schema
   creation is `SQLModel.metadata.create_all`. Alembic lands with M1 when the
   tenancy schema starts carrying real config.
6. **M0 e2e scope.** Playwright covers the public landing page and the
   anonymous→sign-in redirect with placeholder Clerk keys. Signed-in flows
   join at M1 with real test-instance keys.
7. **Clerk placeholder keys in CI are `pk_live_`-style.** Dev-instance keys
   (`pk_test_`) trigger Clerk's dev-browser handshake redirect for anonymous
   visitors, which breaks e2e against a key that points at a nonexistent
   Clerk instance. Production-style placeholders skip the handshake; no Clerk
   network traffic happens in CI either way.
