# Deferrals

Tree-visible pointers to deferred work, per the breadcrumb rule in
`home/skills/drain/SKILL.md` § 1: scope found mid-batch is filed as a new item,
and a line here (or a `DEFERRED: AB#NNN` comment at the site) makes the deferral
discoverable from the code. The board is the source of truth — each line points
to its item, it is not a second record.

- AB#685 — runtime-currency gate false-STALE when integrate runs from an item worktree — site: home/hooks/gate-runtime-currency.sh
- AB#686 — Routing field: agent name vs classification — site: home/skills/drain/references/dispatch.md
- AB#687 — live board adapters' query/list reads return a lying empty without credentials — site: scripts/boards/
- AB#776 — one-writer gate can't tell two clones' drains apart (machine-wide runner-id) — site: scripts/boards/resolve-runner-id.sh
- AB#797 — install.sh should refuse to run from a linked worktree — site: scripts/install.sh
- AB#801 — install.sh hooks step should refuse when the environment hides git config — site: scripts/install.sh
- AB#826 — Azure DevOps get_comments reads one page, never following its continuation token — site: scripts/boards/azuredevops.sh
- AB#829 — enforce bash for every executed drain reference block (zsh fail-open in protected-path trigger and verify_allowlist) — site: home/skills/drain/references/change-flow.md
- AB#830 — harden review-worktree teardown and comment holds (AB#824 round-3 findings) — site: home/skills/drain/references/change-flow.md
- AB#873 — port credential broker: sandboxed sessions never touch credential stores (board/forge port calls run sandbox-disabled until then) — site: scripts/boards/azuredevops.sh
