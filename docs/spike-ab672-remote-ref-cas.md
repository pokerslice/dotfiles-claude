# Spike AB#672 — remote-ref CAS on GitHub and Azure DevOps

**Date:** 2026-10-01 · **Runner:** drain-mui-1 · **Git client:** 2.50.1
(Apple Git-155) · **Verdict: GO — ref-namespace (`refs/queue/*`)**, no branch
fallback needed. Feeds A2 (AB#674); the backend design this spike de-risks is
specified in AB#674's description (fetch → read → compute → commit(parent=old) →
`push --force-with-lease`) and the Epic AB#667 tree.

Both shipped forge adapters' hosts were probed with the same four-step sequence
plus cleanup: create a non-branch ref, CAS-update it with the correct expected
sha, CAS-update it with a stale expected sha (must be refused), round-trip the
state back, then delete — plus a concurrent two-writer race probe (below). All
probes used throwaway commit objects and scratch refs
(`refs/queue/spike-ab672-d4f7`, `…-race2`), deleted and verified gone
afterwards. No branch, no existing ref, and no working tree was touched on
either host. Credentials are redacted throughout.

**Probe identity.** Every probe ran under the operator's own interactive
identity: on AzDO, a short-lived user AAD bearer token passed via
`http.extraHeader` and held in memory only; on GitHub, the operator's normal git
credentials. No service principal, workflow token, or board-adapter identity
was used, so nothing here shows what a least-privilege identity can do (see
finding 4).

**Fast-forward status.** The parent relationship of the probe commits (whether
c2's parent is c1) was not recorded, so whether step 2 on either host was a
fast-forward is unknown.

## GitHub (`github.com/pokerslice/dotfiles-claude`)

| # | Command (abbreviated) | Outcome (verbatim, trimmed) |
|---|---|---|
| 1 | `git push origin <c1>:refs/queue/spike-ab672-d4f7` | `* [new reference] 3e31d8c... -> refs/queue/spike-ab672-d4f7` |
| 2 | `git push --force-with-lease=refs/queue/spike-ab672-d4f7:<c1> origin <c2>:refs/queue/spike-ab672-d4f7` | `3e31d8c..e775be3  ... -> refs/queue/spike-ab672-d4f7` |
| 3 | same lease `:<c1>` again (remote now at `<c2>`) | `! [rejected] ... (stale info)` — exit 1 |
| 4 | `git fetch origin refs/queue/spike-ab672-d4f7` → `git rev-parse FETCH_HEAD` | `e775be3981887a41879cb193735b6219b1de26e4` — exact round-trip |
| 5 | `git push origin :refs/queue/spike-ab672-d4f7` → `git ls-remote origin 'refs/queue/*'` | `- [deleted]` → empty listing |

c1 = `3e31d8c0a122e1093681fd696a4777b69f6c7140`, c2 = `e775be3981887a41879cb193735b6219b1de26e4`.

## Azure DevOps (`dev.azure.com/kjell0687/KjellDev/_git/recording`)

| # | Command (abbreviated) | Outcome (verbatim, trimmed) |
|---|---|---|
| 1 | `git -c http.extraHeader="Authorization: Bearer <REDACTED>" push <url> <c1>:refs/queue/spike-ab672-d4f7` | `* [new reference] 3cde020... -> refs/queue/spike-ab672-d4f7` |
| 2 | `... push --force-with-lease=refs/queue/spike-ab672-d4f7:<c1> <url> <c2>:...` | `3cde020..7233356  ... -> refs/queue/spike-ab672-d4f7` |
| 3 | same lease `:<c1>` again (remote now at `<c2>`) | `! [rejected] ... (stale info)` — exit 1 |
| 4 | `... fetch <url> refs/queue/spike-ab672-d4f7` → `git rev-parse FETCH_HEAD` | `7233356f143236979ac67d62fdbf7f03d3b9baf4` — exact round-trip |
| 5 | `... push <url> :refs/queue/spike-ab672-d4f7` → `ls-remote 'refs/queue/*'` and `'refs/heads/queue/*'` | `- [deleted]` → both listings empty |

c1 = `3cde02019c17a62a8856b0de8f73e8386c1fd4d7`, c2 = `7233356f143236979ac67d62fdbf7f03d3b9baf4`.

## Concurrent two-writer race probe (server-side enforcement, observed)

Two push processes sharing one object store raced the same CAS update — same
expected lease (`<ref>:<c0>`), different new commits (A, B), fired concurrently —
so both passed the client-side advertisement check and the decision fell to the
server. Scratch ref `refs/queue/spike-ab672-race2`, both hosts. This is a
**single trial per host**: only the `-race2` trial's results are recorded here,
and nothing about any earlier trial is recorded.

| Host | Loser's rejection (verbatim, trimmed) | Winner | Final ref |
|---|---|---|---|
| GitHub | `! [remote rejected] ... (cannot lock ref 'refs/queue/spike-ab672-race2': is at 8281222... but expected bac7496...)` — exit 1 | B (`8281222b1efa6eba50b5241efcec4678cefdcb32`) | = winner |
| AzDO | `! [remote rejected] ... (TF401028: The reference 'refs/queue/spike-ab672-race2' has already been updated by another client, so you cannot update it. Please try again.)` — exit 1 | B (`f05c48401de5f3b4f547a345eec0eba255d2ca13`) | = winner |

In that single trial per host there was exactly **one winner**, the final ref
value equals the winner's commit, and the loser's rejection is **server-side** (both messages are
`[remote rejected]`, emitted after the pack was sent — GitHub compares the
old-oid under its ref lock; AzDO raises its own TF401028 concurrency error).
Cleanup verified: `ls-remote 'refs/queue/*'` empty on both hosts afterwards.

## Findings

1. **Both hosts accept the custom `refs/queue/*` namespace** for push, fetch,
   update and delete. No server-side refusal, no policy intervention, no
   namespace rewrite — observed for one repository and one identity per host
   (the operator's; see *Probe identity*), not for every repository or
   identity. The branch fallback (`queue/state` as a real branch) is therefore
   **not needed** on this evidence and was not probed.
2. **Sequential CAS semantics are identical on both hosts**: a
   `--force-with-lease=<ref>:<sha>` whose expected sha matches the remote
   succeeds; a stale expected sha is refused with `! [rejected] ... (stale
   info)` and exit 1.
3. **Concurrent one-winner enforcement is server-side, observed in a single
   trial per host** (race probe above). The `stale info` refusal of finding 2 is the *client*
   declining against a fresh advertisement; when two writers pass that check
   simultaneously, the *server* rejects the loser — GitHub with `cannot lock
   ref ... is at <new> but expected <old>`, AzDO with `TF401028`. The two
   rejection texts differ by host and by stage, so A2's loser path must treat
   **any** rejected push of the state ref as "re-fetch, recompute, retry
   (bounded)" — never match on a specific error string. The two-clone
   conformance proof (AB#677) remains the acceptance gate for the full backend
   under real contention.
4. **Quirks and identity.** AzDO: the `az repos` CLI was *not* authorized for
   the operator's identity (`TF400813`) while git-over-HTTPS with that same
   user's AAD bearer token (resource `499b84ac-1321-427f-aa17-267ca6975798`)
   worked fine. What carries over to A2 is the **transport** — a bearer header
   over git-HTTPS, not `az repos` — not the identity. The board adapter's
   identity cannot be reused for these pushes: its least authority is Work
   Items read & write with no repository scope
   ([`docs/board-port.md`](board-port.md), authority table), and the CI
   service principal has work-item write only, with no code rights
   ([`README.md`](../README.md), release write-back section). A2 must
   provision and verify a least-privilege push identity with repository
   Contribute rights on the queue ref, plus whatever each host additionally
   requires to delete or force-update a ref (to be verified by A2).
   Non-branch refs do not appear in either host's branch UI (expected; the audit
   trail is read with `ls-remote`/`fetch`, which is sufficient for the queue).
   GitHub: no quirks observed.

## Go / No-Go for A2 (AB#674)

**GO: ref-namespace.** Implement the remote-ref CAS backend on
`refs/queue/integration-state` per AB#674's description: fetch → read → compute →
`commit-tree` (parent = expected old) → `push --force-with-lease=<ref>:<expected>`,
bounded retry + backoff on *any* rejection (finding 3), fail closed on
exhaustion. One-winner behavior under concurrency was server-enforced on both
hosts in a single trial per host (race probe above); AB#677's two-clone proof
remains the acceptance gate before the backend is relied on.

Preconditions for A2 that this spike did not establish:

- **Push identity.** Provision and verify the least-privilege push identity
  described in finding 4; the probes' operator identity is not it.
- **Update without force-push rights.** A2's real path is `commit-tree` with
  parent = old, i.e. a fast-forward. Because the probes' fast-forward status was
  not recorded, A2 must confirm that this update succeeds under an identity
  without force-push rights.

**Branch fallback (contingency, not probed).** The fallback would be a real
branch (e.g. `queue/state`) updated with the same lease semantics. Its cost is
exposure to branch policies and protection rules, plus noise in the branch UI.
It was not probed, and no code path for it is required.
