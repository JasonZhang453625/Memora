# Memora Pi device-client tools

For the negotiated cloud execution path, see [Cloud Agent P1 and P2](CLOUD_AGENT.md).
The same read and draft tool names can execute inside the backend. They do
not require a device lease in that case. Review and approval remain separate.

This document records the exact client-side contract. The backend harness
document remains authoritative for the complete Pi loop and provider prompts.

## Optional personal memory for protocol v4

The client negotiates `agent.longTermMemoryVersion = 1` independently from
`personalContext` and the note editor. A device chat may send `memory_action`
with `tool` (remember, update_memory, forget_memory, recall), `revision`
(initial or a v4 UUID), `direct` and optionally `optional: true` for a single
model-selected recall or an automatic observation. For a mixed request,
optional remember may add `clause: [start, length]` in UTF-16 units in the
trimmed current question (length 1–120). The server presents that literal
slice as `memory_candidate` in the user turn. The agent continues the
original task after the device response and accounts for every model step.
The model cannot supply values, targets or a user ID. The lease carries only the revision. The device
checks the original message again before acting. The result schema is
`{schemaVersion:1, status, truncated:false, text?}`. An error or empty result
has no text. Success uses saved, updated, forgotten, found, listed, introduction or settings,
with bounded text. This plan and old inline personal_context are mutually
exclusive. Other authorized tools can continue in the same user request.
Listing, checking settings, managing sources and forgetting standalone
facts use the device directly, without a hosted run. Past chats have an
account and device scoped generation by default. A skipped optional write
does not disqualify an otherwise eligible past statement. The server uses
the legacy context dates for validation and ordering, then omits recording
dates from model-visible facts, excerpts and automatic article lookups.
Dates within the actual content remain intact.
See [personal memory](PERSONAL_AGENT_MEMORY.md) for consent and retention.

## Protocol scope (v2.9.0 client, reviewed 2026-12-15)

The v2.9.0 client request path in `hosted_agent_service.dart` sends
`protocol_version: 4` and `prompt_spec: memora.chat@2`, with structured question,
history, knowledge mode, length, language and tool settings. Chat protocol v4,
device-tool capabilities and sync protocol v3 are separate contracts.

`rag_conversation_service.dart` prefers the structured Hosted chat stream. The
prompt-asset description below applies to the legacy compatibility path, not
the current v4 request body. Outside combined note runs, private history or attachments disable
web search. Model and tool availability must also pass
`hosted_ai_capabilities.dart` validation; this document does not prove current
server capabilities or authenticated acceptance.

See [current implementation](CURRENT_STATUS.md) and [documentation index](README.md).

## Optional personal context v1

A v4 model must advertise `agent.personalContext` version 1. If it offers
editing, `agent.combinedContextNoteTools` must also be true. Otherwise the
client keeps ordinary tools and omits personal context. Web, attachment
and explicit Skill turns skip automatic context without removing tools.

Past statements are available automatically in both knowledge modes on a
server that also advertises device memory. Clients talking to older servers
send these excerpts only in hybrid mode. A prior personal statement can
support a personal answer in knowledge-only mode. An inquiry or article
suggestion alone cannot supply that evidence. A local text turn can
independently suggest a saved web article. The initial request contains
its title, date and revision. Only a verified device result supplies excerpts.
Automatic selection and reminders require a matching library owner. An
unbound library cannot be claimed implicitly by chat. History-only source
bindings stay on the device. On follow-up, revalidate all dependencies
before replaying a previous answer and fetch at most one primary suggestion.
Other sources can be retrieved through explicit device searches.

A suggestion can be declined without a citation. Explicit retrieval retains
citation checks. Knowledge-only chat requires evidence. Suggestions never
authorize writes. The editor still needs a run grant and a reviewed proposal.

## Optional note editor v1

The v4 client checks the model's existing device-tool capability and the separate
`agent.noteEditor` descriptor. It requires version 1 and exactly `read_note`,
`list_note_folders` and `propose_note`. Eligible chats automatically send
`note_editing: true` with local knowledge enabled. When
`agent.combinedNoteTools` is true, attachments and note tools can coexist,
and web search follows the chat setting even with private history. The model
is instructed to use public search terms only. Older servers keep their
existing restrictions. Device calls execute sequentially within a run.
See [note review, storage and migration](NOTE_EDITOR.md).

A read returns one bounded field and a run-scoped revision. An edit must carry
a reference from this run and a matching revision. A proposal returns only
status and protocol fields. After a successful proposal, a compatible agent may explain the proposed changes and answer follow-up questions. Do not infer that the note has been saved from the text of that response.
`pending_review` indicates a device-local draft. Applying it requires the
device's own confirmation UI. Neither messages nor tool output authorize a write.

## Device note listing v1

When the server advertises `agent.noteListingVersion = 1`, a v4 note-enabled
client includes `note_listing_offset_minutes` (the current device UTC offset,
including zero). The server freezes the clock in the run instructions and
enables `list_notes` only for that opt-in. The v1 editor tool list stays unchanged.

The default query lists all types by descending `created_at`. Use `sort_by`,
`order`, and optionally a separate `time_field` for `start_time` (inclusive)
and `end_time` (exclusive), both ISO timestamps with explicit offsets.
`updated_at` includes automatic processing. Filters combine by intersection.
`type` accepts all, web, file or note. Use an exact unique folder name in
`folder` (empty for unfiled), exact `tags` (all required) and a case-insensitive
literal `query`. Pages default to 10 and allow up to 20 rows within device budgets.
Repeat the same arguments with the returned cursor. A change in ordered IDs
or sort timestamps invalidates the cursor. Start again on `stale_cursor`.

A single matching result, an explicit first-page limit of one or a successful
`read_note` can select a target. The next completed-history follow-up in the
same account, device and thread can request `{"previous":true}` alone.
The phone resolves its local journal and issues a fresh run-scoped reference.
Missing targets return `not_found`. Never replace them with the newest item.
A fresh read and revision check still precede an edit proposal.

## Legacy client prompt

The Flutter asset `assets/prompts/chat/agent_system.txt` is sent only for a
hosted, attachment-free protocol-v3 run. At runtime it substitutes:

- `knowledgeMode`: exactly `only` or `hybrid`;
- `lengthRule`: the existing concise/detailed prompt asset;
- `webRule`: the explicit per-chat web-search permission;
- `langHint`: the configured answer-language instruction.

The backend appends its device-tool policy and owns the tool schemas. Attachment
runs keep device tools disabled. The current app uses hosted AI.

## Privacy and ownership

With `cloud_agent.library=true`, the server executes these tool names against
the account's current synced items. The new backend builds BGE article and
passage vectors from synced content, independently of the Android index.
It combines semantic and lexical rankings and binds the matched passage to
a run-scoped reference and the current sync sequence. The server validates
that sequence again before publishing. The wire format is unchanged.

On the Android device route, ordinary `local_search` fuses on-device keyword and BGE vector
rankings with reciprocal rank fusion. It never calls an embedding endpoint.
The parent vector covers the title, published retrieval text and tags.
Child vectors cover the overview, individual key points, conclusion and
passages of saved source text. Each article contributes at most one rank
per channel. Missing, stale or incompatible vectors are ignored and keyword
search remains available during indexing. Vectors stay on the device.

When a passage matches, ordinary search may send a bounded source excerpt
to the hosted model. A run-scoped reference lets `read_article` expand that
passage while the source fingerprint matches. Personal context remains
limited to the published revision. Handwritten `notes` are excluded from
the index. Reading a saved article never appends the user's annotations.
Access to those annotations uses the authorized note tool on a request
about the user's writing. Standalone notes retain their editor lookup path.

The Memora article vault is device-local, not account-partitioned. A newly
signed-in account on the same device may deliberately start a new run against
that device vault. An existing run, opaque article reference, or receipt is
bound to the immutable `(ownerUserId, ownerDeviceId, runId)` tuple, so account
or device switching cannot take over earlier work.

Ordinary tools return bounded memory or source excerpts and omit personal note
text and local identifiers. In a chat with note tools the Agent can request
specific handwritten text, page snapshots, summaries, URLs, tags, folder
names and attachment counts with the hosted model. No tool exposes internal
article identifiers, app file paths or attachment bytes as metadata.
`article_ref` is random and run-scoped; it is removed before chat history, UI,
or retrieval logs are persisted. A terminal answer maps validated `[n]`
citations back to still-existing local article ids and then deletes the run's
reference and receipt records.

Logout and account switching suspend execution and close active transports;
they do not cancel the server run or destroy a ready receipt. Stop and chat
deletion revoke local execution immediately, while the existing durable chat
cancellation/tombstone flow remains the single owner of backend cancellation.

## Recovery invariant

REST pending/claim/call-status/result endpoints are the source of truth. The
app-global host consumes `client_tool.pending` SSE events only as payload-free
wake signals and immediately fetches authoritative REST pending. It also polls
REST every 800 ms, so a lost SSE event, closed ChatScreen, or process recovery
still makes progress. Before a
claim request the client persists a random
`claimRequestKey`. Before PUT it persists the strict result and a random
`resultReceiptKey`. Lost responses and process restarts therefore replay the
same key and payload. The host validates its auth user/device generation
before and after every asynchronous boundary and runs at most two calls in
parallel globally. A same-owner access-token refresh stays inside that
generation so the transport can replay the exact durable idempotency key and
payload; another user or device is fenced before replay.

If a durable receipt is absent from `pending`, the host queries its exact
token-free call status. `completed` acknowledges only the receipt and keeps
run-scoped article references for final citation resolution; `pending`
authorizes a new claim/result key; `claimed` replays only an existing local
token/result for the same lease epoch; `cancelled` and `expired` never execute.

The error-code policy is intentionally narrow:

- `client_tool_lease_expired` and `client_tool_fenced` preserve the durable
  result and wait for an explicit `pending` transition before reclaim;
- `client_tool_claim_key_expired` rotates the key only after this exact call
  was already observed `pending`;
- `client_tool_result_token_limit_exceeded`,
  `client_tool_result_too_large`, `invalid_client_tool_result`,
  `client_tool_result_budget_exceeded`, and `IDEMPOTENCY_CONFLICT` quarantine
  the receipt and never hot-replay it.
