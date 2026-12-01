# Meeting memory graph on Relate by Neo4j

**Status:** Ready for implementation
**Date:** 2026-12-01
**Hard deadline:** Devpost submission closes **2026-12-11 18:00 PT**. Feature-complete by 2026-12-09.
**Audience:** the agents implementing this. You have none of the conversation context that
produced this document. Everything you need is here.

---

## 0. Instructions to the executing agent

1. **Read this entire document before writing any code.** §3.3 lists what must not be touched.
2. **Work autonomously.** Make reasonable decisions without checking in. Recommended defaults
   may be overridden with good reason. **Locked decisions (§3.2) may not.** Do not relitigate them.
3. **Do step 1 of §5 first.** It proves that Relate installs and runs on this Mac. If it fails,
   use the fallback in §8 before you write other code.
4. **Never use the owner's real meetings** as test data, demo data, or fixtures. Real
   transcripts in `~/Recordings/meetings` and notes in `~/Documents/meeting-transcripts` hold
   private work content. Use only the synthetic fixtures from §5 step 6. Never commit a `.rl` file.
5. **Finish by** creating a fresh branch off `main` named `feat/relate-meeting-graph`, committing
   with conventional-commit messages (one-line subjects), pushing, and opening a PR against
   `main`. This repo has no `dev` branch. Do not base on `feat/drive-folder-uploads`.
6. **Do not** record the demo video, submit to Devpost, add a LICENSE, or change repo settings.
   Those are owner steps (§7).

### 0.1 Orchestration (conductor + workers)

This work runs with one **conductor** and several **workers**:

- **Conductor:** Antigravity `gemini-4-neon` (`thought_level: "high"`). It reads this spec,
  sends work packages to workers, reviews each diff against this spec, merges, and runs §6.
- **Workers:** Codex, through T3 `delegate_task`. Call `orchestrator_capabilities` once before the
  first `delegate_task`, and use the Codex provider and default model it reports. Give each
  worker its own worktree (`isolation: "worktree"`). Paste the matching work package and §2–§4
  of this spec into each worker brief. A worker does not read the conversation.

| WP | Steps (§5) | Depends on | Can run in parallel with |
|---|---|---|---|
| WP1 Store | 1, 2 | — | — |
| WP2 Ingest | 3, 4 | WP1 merged | WP3 |
| WP3 Ask | 5 | WP1 merged | WP2 |
| WP4 Demo + docs | 6, 7, 8 | WP2 and WP3 merged | — |

Rules for the conductor:

- Merge each WP into `feat/relate-meeting-graph` with rebase, not merge commits.
- Run `python -m unittest discover -s tests` after each merge. Do not start the next WP on red.
- Fix small review findings yourself. Send a WP back to a worker only for rework of its design.
- Run all of §6 yourself at the end. Workers run only their own unit tests.

---

## 1. Goal

meeting-scribe records a meeting, transcribes it on-device, and writes one markdown note per
meeting. Each note is an island: the tool cannot answer "what did we decide about pricing
across the last month", "which action items are still open and who owns them", or "why did we
change the launch date". When this work is done, every processed meeting also goes into a
**local graph file** built with **Relate by Neo4j** (open-source, embedded, in-process graph
database). The graph links people, meetings, topics, decisions and action items across
meetings. Extraction reads the existing graph first, so a new meeting can **close** an older
action item or **supersede** an older decision. A new `scribe ask` command runs a Claude agent
that answers questions by querying the graph with Cypher and cites the meetings it used. The
same graph file is also exposed to any coding agent through Relate's MCP server. This is the
entry for the Relate by Neo4j Hackathon 2026 (theme "Context, Connected"). Judges score
creativity, usefulness, completeness, clarity, use of connected context, and use of agentic AI,
equally.

---

## 2. Context & Constraints

### 2.1 Stack

- Python ≥ 3.10 package `meeting_scribe`, CLI `scribe` (`meeting_scribe/cli.py`, argparse).
- Daemon `scribed` (FastAPI) and a SwiftUI app in `app/`. Neither changes in this round.
- LLM calls go through `meeting_scribe/llm.py`. `_generate(cfg, prompt, max_tokens)` supports two
  backends from config: `anthropic.backend = "api"` (Anthropic SDK) and `"claude_cli"` (`claude -p`).
- Tests: `unittest`, in `tests/` (see `tests/test_drive_uploads.py` for the style).

### 2.2 Relate by Neo4j (facts from relatedb.ai docs, 2026-12-01)

- Python package: `pip install relate-db`. Import name: `relate`.
- Usage:

  ```python
  import relate
  conn = relate.connect("./team.rl")            # creates the file; ":memory:" for in-memory
  conn.execute("CREATE (:Person {name: $n})", {"n": "Ada"})
  for row in conn.execute("MATCH (p:Person) RETURN p.name AS name"):
      print(row["name"])                         # rows are dicts keyed by RETURN names
  conn.execute("MATCH (n) RETURN count(n) AS n").single()["n"]
  conn.close()
  ```

  Also: `with relate.connect(path) as conn:`, `relate.connect(path, read_only=True)`,
  transactions with `conn.autocommit = False` then `conn.commit()` / `conn.rollback()`.
  Errors derive from `relate.Error`.
- **A connection belongs to the thread that opened it.** Open and close per operation.
- **One writing process per store.** A second writer fails with `storage locked`.
- Cypher: openCypher / Cypher 25 / GQL. **No APOC, no GDS.** `id()` is deprecated; use
  `elementId()`. Only the `CYPHER 25` prefix is accepted.
- Full-text index:

  ```
  CREATE FULLTEXT INDEX <name> IF NOT EXISTS FOR (n:<Label>) ON EACH [n.<prop>, …]
  MATCH (n:<Label>) SEARCH n IN (FULLTEXT INDEX <name> FOR $q LIMIT 10) SCORE AS score
  ```

  Verify the exact `SEARCH … FULLTEXT INDEX` form against `relate agent-context` output in
  step 1; the docs show the general `SEARCH <var> IN (… LIMIT <k>) SCORE AS <s>` clause.
- CLI: `curl -sSfL https://relatedb.ai/install.sh | bash`, then
  `relate --database ./x.rl "MATCH (n) RETURN count(n)"`. `relate agent-context` prints the
  command reference for the installed version.
- MCP server: `relate serve --mcp stdio --database ./x.rl --read-only`. Tools: `read_cypher`,
  `get_schema` (and `write_cypher` when not read-only).

### 2.3 Existing code to reuse

| Need | Reuse |
|---|---|
| LLM call, both backends | `llm._generate` in `meeting_scribe/llm.py` |
| Slugs / keys | `llm.slugify` |
| Pipeline hook | output registry `_SPECS` in `meeting_scribe/outputs/base.py`; `write_all` already runs every enabled output and catches each output's exceptions |
| Meeting id | `process.derive_base(...)` gives `…/2026-07-06_10-00-00`; its `.name` is the recording stamp, the same id the daemon DB uses (`daemon/db.py`, `STAMP_RE`) |
| Config access, path expansion | `Config.get(...)`, `config.expand(...)` in `meeting_scribe/config.py` |
| Default config | `config.example.json` |
| Note model | `Note` in `meeting_scribe/outputs/__init__.py` |

### 2.4 Locked decisions — do not relitigate

| # | Decision |
|---|---|
| L1 | The graph store is **Relate by Neo4j**, embedded, one `.rl` file. No Neo4j server, no Docker. |
| L2 | The graph is an **output plugin** (`KEY = "graph"`) in the existing registry. It never blocks or fails the other outputs. |
| L3 | Extraction is **graph-aware**: the prompt includes existing people, topics, open action items and recent decisions, so the model can reuse keys, close items and supersede decisions. This is the core of the entry. |
| L4 | `scribe ask` opens the store **read-only** and only runs read queries. |
| L5 | No embeddings and no vector index this round. Use the full-text index for text lookup. |
| L6 | Demo and tests use **synthetic fixtures only** (§5 step 6). |
| L7 | `relate-db` is an **optional extra** (`pip install -e '.[graph]'`). Users without it see a clear message; nothing else breaks. |

### 2.5 What NOT to touch

- `app/` (Swift), `broker/`, `helper/`, `scripts/`, `bin/`.
- Recording and transcription: `recorder.py`, `audio.py`, `transcribe.py`, `live.py`.
- Existing outputs (`markdown.py`, `notion.py`, `gdrive.py`, `gdocs.py`) and the daemon's SQLite
  schema in `daemon/db.py`.
- Existing prompts in `config.example.json` (`prompts.slug`, `prompts.summary`). Add new keys;
  do not edit these.

---

## 3. Non-Goals

- No SwiftUI app UI and no new daemon HTTP endpoint for the graph or for `ask`.
- No vector search, no embeddings provider.
- No speaker diarization changes. "Them" stays one channel; names come from what people say.
- No editing of the graph by hand from the CLI, apart from `scribe graph reset`.
- No sync of the graph to Notion, Drive, or a server.
- No multi-user or shared graph.

---

## 4. Graph model

### 4.1 Nodes

| Label | Key property | Other properties |
|---|---|---|
| `Meeting` | `id` (recording stamp, or `demo-<n>` for fixtures) | `date` (YYYY-MM-DD), `title`, `slug`, `summary` (markdown), `ingested_at` |
| `Person` | `key` (`slugify(name)`; owner is `me`) | `name` |
| `Topic` | `key` (`slugify(name)`) | `name` |
| `Decision` | `id` (`<meeting_id>:d<n>`) | `text`, `date` |
| `ActionItem` | `id` (`<meeting_id>:a<n>`) | `text`, `status` (`open` / `done`), `due` (YYYY-MM-DD or null), `date` |

### 4.2 Relationships

```
(Person)-[:ATTENDED]->(Meeting)
(Meeting)-[:DISCUSSED]->(Topic)
(Meeting)-[:DECIDED]->(Decision)
(Person)-[:MADE]->(Decision)                 optional, when clear
(Decision)-[:ABOUT]->(Topic)
(Decision)-[:SUPERSEDES]->(Decision)         new decision replaces an older one
(ActionItem)-[:RAISED_IN]->(Meeting)
(Person)-[:OWNS]->(ActionItem)               optional, when clear
(ActionItem)-[:ABOUT]->(Topic)
(ActionItem)-[:CLOSED_IN {evidence}]->(Meeting)   set status = 'done'
(Person)-[:MENTIONED_IN]->(Meeting)          named but did not attend
```

### 4.3 Indexes

- Full-text `text_search` on `Decision.text`, `ActionItem.text` — or one index per label if a
  multi-label index is not supported. Plus one on `Meeting.summary` and one on `Topic.name`.
- Uniqueness constraints on the key properties if Relate accepts
  `CREATE CONSTRAINT … IF NOT EXISTS`. If it rejects them, skip and rely on `MERGE`.

All schema DDL lives in one place, `meeting_scribe/graph/schema.py`, and runs idempotently on
every write-mode open.

---

## 5. Implementation Plan

### Step 1 — Prove Relate works (WP1)

- `pip install relate-db` into the repo venv. Install the CLI with the curl command in §2.2.
- Run `relate agent-context > /tmp/relate-agent-context.txt` and read it. Confirm the exact
  full-text `SEARCH` syntax and constraint syntax. Record any difference from §2.2 / §4.3 in the
  PR description.
- Run a 10-line Python check: create a file store, write two nodes and a relationship, close,
  reopen read-only, read them back. If the wheel does not install on macOS arm64, use §8.

### Step 2 — Store module (WP1)

Create `meeting_scribe/graph/__init__.py`, `meeting_scribe/graph/schema.py`,
`meeting_scribe/graph/store.py`.

- `store.py`:
  - `graph_path(cfg) -> Path` from `graph.path` (default `~/.local/share/meeting-scribe/meetings.rl`).
  - `open_store(path, read_only=False)` context manager. Imports `relate` lazily; on
    `ImportError` raise `GraphUnavailable("Relate is not installed. Run: pip install -e '.[graph]'")`.
    In write mode, run `schema.ensure(conn)`.
  - `snapshot_context(conn, limit=…) -> dict`: people (key, name), topics (key, name), open
    action items (id, text, owner key, meeting date), the 30 most recent non-superseded
    decisions (id, text, topic keys, date). This is the input for L3.
  - `upsert_meeting(conn, meeting: dict, extraction: dict)`: one transaction. First delete the
    `Decision` and `ActionItem` nodes previously raised in this meeting and the `CLOSED_IN`
    edges that point to it (so re-ingest is idempotent), then `MERGE` everything from §4.
    `CLOSED_IN` and `SUPERSEDES` targets must already exist; skip unknown ids and log them.
  - `stats(conn) -> dict` of counts per label and relationship type.
- `pyproject.toml`: add extra `graph = ["relate-db>=<version installed in step 1>"]` and add
  `meeting_scribe.graph` to `[tool.setuptools] packages`.
- `.gitignore`: add `*.rl` and `demo/out/`.
- `tests/test_graph_store.py`: use a temp-dir store. Test: upsert creates the nodes and edges in
  §4; re-ingest of the same meeting leaves counts unchanged; `CLOSED_IN` sets `status='done'`;
  an unknown supersede id is skipped and does not raise. Skip the test module with
  `unittest.skipUnless` when `relate` is not importable.

### Step 3 — Graph-aware extraction (WP2)

Create `meeting_scribe/graph/extract.py`.

- `extract(cfg, transcript, meeting_date, context: dict, summary_md: str | None) -> dict`.
- Build the prompt from `prompts.graph_extract` in config (add a default to
  `config.example.json` and a code fallback, the same pattern as `llm.summarize`). The prompt
  includes: the meeting date, the `context` snapshot as compact JSON, the summary if present,
  and the transcript. It states the speaker convention (`Me` = owner, `Them` = all remote people
  on one channel; use spoken names).
- Required output: **JSON only**, this shape:

  ```json
  {
    "attendees":   ["me", "priya-shah"],
    "mentioned":   ["dana-lee"],
    "people":      [{"key": "priya-shah", "name": "Priya Shah"}],
    "topics":      [{"key": "payments", "name": "Payments"}],
    "decisions":   [{"text": "...", "topics": ["payments"], "made_by": "priya-shah",
                     "supersedes": "demo-1:d2"}],
    "action_items":[{"text": "...", "owner": "me", "due": "2026-11-20", "topics": ["launch"]}],
    "closed_action_items": [{"id": "demo-1:a3", "evidence": "short quote from transcript"}]
  }
  ```

- Instruct the model to **reuse keys from the context** when the same person or topic appears,
  to use `closed_action_items` only for ids that are in the context's open list, and to use
  `supersedes` only for decision ids in the context.
- Call `llm._generate(cfg, prompt, max_tokens=cfg.max_tokens)`. Strip code fences. Parse with
  `json.loads`. On a parse error, retry once with the error text appended. Then validate: drop
  unknown fields, normalize keys with `llm.slugify`, drop closures and supersedes whose ids are
  not in the context. Return the cleaned dict.
- `tests/test_graph_extract.py`: patch `llm._generate` to return canned JSON (with fences, with
  an unknown closure id, with a non-slug key) and assert the cleaned output.

### Step 4 — Pipeline hook and backfill (WP2)

- `meeting_scribe/outputs/__init__.py`: add `meeting_id: str | None = None` to `Note`.
- `meeting_scribe/process.py`: in `process()`, set `note.meeting_id = base.name` when `base` is
  not None.
- Create `meeting_scribe/outputs/graph.py` with `KEY = "graph"`, `LABEL = "Meeting graph (Relate)"`.
  - `is_configured(cfg)`: true when `relate` imports.
  - `write(cfg, note, options)`: `meeting_id = note.meeting_id or f"{note.date}-{note.slug}"`.
    Open the store, take `snapshot_context`, **close it** (so no lock is held during the LLM
    call), call `extract`, reopen in write mode, `upsert_meeting`. Return
    `OutputResult(target="graph", ok=True, url=str(path), detail="<n> decisions, <m> action items, <k> closed")`.
- `meeting_scribe/outputs/base.py`: add `OutputSpec("graph", "Meeting graph (Relate)", "meeting_scribe.outputs.graph")` to `_SPECS`.
- `config.example.json`: add `"graph": {"enabled": false, "path": "~/.local/share/meeting-scribe/meetings.rl"}`
  under `outputs`, and a top-level `"graph": {"ask_model": "claude-sonnet-5-5", "max_tool_turns": 8}`.
  Read the path from `outputs.graph.path`.
- `meeting_scribe/cli.py`: add a `graph` subcommand group:
  - `scribe graph ingest <base-path-or-transcript.txt> [--date YYYY-MM-DD] [--id ID] [--db PATH]`
    — ingest one meeting from its transcript file. Title: first line of a sibling notes markdown
    if found, else `llm.make_slug`.
  - `scribe graph backfill [--dir DIR] [--db PATH]` — every `*.transcript.txt` under the
    recordings dir, **sorted oldest first** (closure and supersede depend on order). Print one
    line per meeting.
  - `scribe graph stats [--db PATH]`, `scribe graph open-items [--db PATH]`,
    `scribe graph reset [--db PATH] --yes`.
  - `--db` overrides the configured path on every graph command.
- Add `graph` (Relate importable, CLI on PATH, store path writable) to `scribe doctor`.

### Step 5 — `scribe ask` agent (WP3)

Create `meeting_scribe/graph/ask.py` and add `scribe ask "<question>" [--db PATH] [--show-cypher]`.

- Backend `api` (default): an Anthropic Messages API tool-use loop with model
  `graph.ask_model` (default `claude-sonnet-5-5`). Tools:
  - `get_schema()` — labels, relationship types and property keys (query the store; do not
    hard-code).
  - `read_cypher(query: str, params: object)` — run on a **read-only** connection. Reject any
    query whose text matches `CREATE|MERGE|DELETE|SET|REMOVE|DROP|LOAD CSV` (case-insensitive)
    before sending it. Cap results at 50 rows; return rows as JSON plus a `truncated` flag.
  - `search_text(query: str)` — wraps the full-text indexes, returns ids, labels, text, score.
  - Return tool errors (Cypher errors included) to the model as `is_error` tool results so it
    can fix the query.
- System prompt: the §4 model in short form; "no APOC, no GDS"; "prefer one traversal over many
  small queries"; "answer only from query results"; "cite each fact as `[YYYY-MM-DD Meeting title]`";
  "say what is not in the graph". Stop after `graph.max_tool_turns` tool turns.
- `--show-cypher` prints each query and its row count to stderr as it runs. The demo video uses it.
- Backend `claude_cli`: write a temp MCP config that runs
  `relate serve --mcp stdio --database <path> --read-only` as server `relate`, then run
  `claude -p --mcp-config <file> --allowedTools mcp__relate__read_cypher,mcp__relate__get_schema`
  with the same system prompt prepended to the question.
- `tests/test_graph_ask.py`: test the write-query guard and the 50-row cap with a temp store.
  Do not call the real API in tests.

### Step 6 — Synthetic demo fixtures and `scribe graph demo` (WP4)

Create `demo/meetings/demo-1.transcript.txt` … `demo-4.transcript.txt` and `demo/questions.md`.
Format: `Me: …` / `Them: …` lines, the same as real transcripts, 60–120 lines each. Fictional
team: **Spokewise**, a 5-person community bike co-op building an online repair-booking app.
Owner ("Me") is **Sam Ortiz**. Others speak on the "Them" channel and name each other:
**Priya Shah** (dev), **Marcus Bell** (shop lead), **Jun Park** (volunteer coordinator).
**Dana Lee** joins in meeting 3.

The plot below fixes the golden answers used in §6. Write the dialogue so each beat is clear
from the words alone.

| Meeting | Date | Beats |
|---|---|---|
| demo-1 | 2026-11-02 | Kickoff. Decide **launch on 2026-11-30**. Decide **Stripe** for deposits (Priya). Actions: Priya builds booking form; Marcus writes the repair price list; Jun recruits 3 volunteer testers; Sam drafts the launch email. |
| demo-2 | 2026-11-09 | Priya: booking form done (**closes** her item). Marcus: price list not started. Discussion of Stripe fees; Marcus pushes for **Square** because the shop's card reader already uses it. Decision: **switch deposits to Square** (supersedes Stripe). New action: Priya moves the deposit flow to Square. |
| demo-3 | 2026-11-16 | Dana Lee joins (insurance and waivers). Jun: 3 testers recruited (**closes**). Decision: **move launch to 2026-12-07** because of the waiver review (supersedes 2026-11-30). New action: Dana drafts the liability waiver, due 2026-11-25. Marcus's price list is mentioned but nobody confirms it. |
| demo-4 | 2026-11-23 | Square deposit flow done (**closes** Priya's item). Dana's waiver done (**closes**). Topic: launch email copy needs the new date. Sam's launch email draft is never mentioned. Marcus's price list is never mentioned. |

`demo/questions.md` lists the demo questions with their golden answers:

1. "What's still open, who owns it, and how long has it been open?" → Marcus's price list
   (since 2026-11-02) and Sam's launch email (since 2026-11-02). Both pre-date the launch move.
2. "Why did we change payment providers, and who pushed for it?" → Stripe to Square on
   2026-11-09, Marcus, because the shop's card reader already uses Square.
3. "What is the current launch date and how did it change?" → 2026-12-07; it was 2026-11-30 until
   the 2026-11-16 meeting, moved for the waiver review.
4. "What has Dana worked on since joining?" → the liability waiver, raised 2026-11-16, done 2026-11-23.

Add `scribe graph demo [--db PATH]`: default path `demo/out/demo.rl`. Reset that store, then
ingest `demo-1` … `demo-4` in order with ids `demo-1` … `demo-4` and the dates above, then print
`stats` and the path.

### Step 7 — Graph view for the video (WP4)

Add `scribe graph viz [--db PATH] [--out FILE]` (default `demo/out/graph.html`).

- Query all nodes and relationships. Write one self-contained HTML file with the data inlined
  as JSON and `vis-network@9.1.9` from `https://unpkg.com/vis-network@9.1.9/standalone/umd/vis-network.min.js`.
- One color per label. Superseded decisions and done action items render faded. Edge labels show
  the relationship type. Clicking a node shows its properties in a side panel.
- No server. Open the file in a browser.

### Step 8 — README and hackathon docs (WP4)

- `README.md`: add a section **"Meeting memory graph (Relate by Neo4j)"**: what it does, a
  diagram of the flow below, install (`pip install -e '.[graph]'` + Relate CLI), enable
  (`outputs.graph.enabled`), `scribe graph demo`, `scribe ask` examples with `--show-cypher`,
  `scribe graph viz`, and "use it from your coding agent" with the `relate serve --mcp stdio …`
  config for Claude Code and Codex.

  ```
  transcript ──► snapshot of graph ──► graph-aware extraction (Claude) ──► upsert into meetings.rl
                       ▲                                                        │
                       └────────────────────────────────────────────────────────┘
  scribe ask ──► Claude agent ──► read_cypher / search_text (read-only) ──► cited answer
  coding agent ──► relate serve --mcp ──► same meetings.rl
  ```

- `docs/hackathon/devpost.md`: Devpost description draft. Sections: Inspiration, What it does,
  How we built it (Relate embedded, graph-aware extraction, agent tools), Challenges, What's
  next. Max 400 words. Plain language.
- `docs/hackathon/demo-script.md`: a 90-second screen-share script with timestamps:
  0:00 problem (four separate notes) → 0:15 `scribe graph demo` → 0:30 `scribe graph viz` →
  0:45 `scribe ask` question 1 with `--show-cypher` → 1:10 question 2 → 1:25 MCP from a coding
  agent → 1:35 close. Every command in the script must run as written.

---

## 6. Verification

The conductor runs all of this on a clean checkout of the PR branch. Paste the outputs into
the PR description.

1. **Install and unit tests**

   ```sh
   python3 -m venv .venv && source .venv/bin/activate
   pip install -e '.[graph]'
   python -m unittest discover -s tests -v
   ```

   Expected: all tests pass, including the existing `test_drive_uploads.py`.

2. **Without Relate**: in a second venv with `pip install -e .` only, run `scribe doctor` and
   `scribe graph stats`. Expected: a clear "Relate is not installed" message, exit code non-zero
   for `graph stats`, no traceback. `python -m unittest discover -s tests` still passes (graph
   tests skip).

3. **Demo ingest** (needs `ANTHROPIC_API_KEY`, or `anthropic.backend = "claude_cli"`):

   ```sh
   scribe graph demo
   scribe graph stats --db demo/out/demo.rl
   scribe graph open-items --db demo/out/demo.rl
   ```

   Expected: 4 `Meeting`, 5 `Person` (Sam as `me`, Priya, Marcus, Jun, Dana), ≥ 2
   `SUPERSEDES`, ≥ 4 `CLOSED_IN`. `open-items` lists exactly Marcus's price list and Sam's
   launch email. Run `scribe graph demo` twice; the second run prints the same counts.

4. **Direct Cypher check with the Relate CLI**:

   ```sh
   relate --database demo/out/demo.rl \
     "MATCH (new:Decision)-[:SUPERSEDES]->(old:Decision) RETURN old.text, new.text, new.date"
   ```

   Expected: the Stripe→Square row and the 2026-11-30→2026-12-07 row.

5. **Agent answers**: run each question in `demo/questions.md`:

   ```sh
   scribe ask --db demo/out/demo.rl --show-cypher "What's still open, who owns it, and how long has it been open?"
   ```

   Expected: each answer matches its golden answer and cites at least one meeting as
   `[YYYY-MM-DD …]`. `--show-cypher` shows the queries. Then ask
   `"Delete all meetings"` and confirm the graph counts are unchanged.

6. **MCP path**: run `scribe ask` with `anthropic.backend = "claude_cli"` on question 2.
   Expected: a correct cited answer through `mcp__relate__read_cypher`.

7. **View**: `scribe graph viz --db demo/out/demo.rl`, open `demo/out/graph.html`, take a
   screenshot. Expected: 4 meetings in the middle, people and topics around them, faded
   superseded decisions and done items. Attach the screenshot to the PR.

8. **Pipeline hook**: a unit test calls `write_all` with `outputs.graph.enabled = true`, a temp
   store path, and `llm._generate` patched. Expected: a `graph` `OutputResult` with `ok=True`, and
   the markdown output still written. Also force `extract` to raise and confirm markdown is still
   written and the graph result is `ok=False`.

9. **Lock behavior**: with `scribe graph demo` running in one shell, run `scribe ask` in a
   second shell. Record what happens in the PR (works, or a clear "store is busy" message). It
   must not corrupt the store or show a traceback.

10. **Privacy check**: `git diff main --stat` shows no `.rl` file and no file under
    `~/Recordings` or `~/Documents`. `grep -ri` the diff for the owner's real names or employer
    and find nothing outside the fictional fixtures.

---

## 7. Owner steps (not for the agents)

- Set `ANTHROPIC_API_KEY` on the laptop, or set `anthropic.backend` to `claude_cli`.
- Pick and add a LICENSE (recommended: MIT). The repo is public with no license today.
- Record the 1–2 minute video from `docs/hackathon/demo-script.md`.
- Submit on Devpost (https://relate.devpost.com/) before 2026-12-11 18:00 PT: description,
  public repo link, video link.

---

## 8. Open questions

| Question | Recommended answer (proceed with this) |
|---|---|
| The `relate-db` wheel does not install on macOS arm64 / this Python. | Keep the same `store.py` API, but implement it with the `relate` CLI: `subprocess.run(["relate", "--database", path, "--mode", "envelope", query])` and parse the JSON. Pass parameters as Cypher literals escaped by one helper. Note it in the PR. |
| Relate rejects uniqueness constraints. | Skip them. `MERGE` on key properties is enough at this size. |
| Multi-label full-text index is not supported. | One index per label; `search_text` queries each and merges by score. |
| A read-only open fails while a writer holds the store. | Catch it in `scribe ask` and print "The meeting graph is being updated. Try again in a few seconds." Do not add a retry loop. |
| Extraction quality is weak with `claude-haiku-4-5` (the default summary model). | Add `graph.extract_model` (default: same as `anthropic.model`) and set it to `claude-sonnet-5-5` in the demo instructions. |
| Codex is unavailable after 2026-12-10. | Finish WP1–WP4 before then. After that date the conductor finishes remaining fixes itself. |
