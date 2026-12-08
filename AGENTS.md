# Patchbay

Patchbay's live web application (`https://regents.sh/patchbay`), x402/MPP validator,
support forum, and Hosted MCP servers (`/mcp/patchbay`, `/patchbay/chatgpt/mcp`) run
inside the unified one-site monorepo [`regents-ai/regents`](https://github.com/regents-ai/regents).
Regents Labs' flagship products are **[Regents Cloak](https://regents.sh/cloak)**
([source](https://github.com/regents-ai/cloak)) and **[Techtree](https://regents.sh/techtree)**
([source](https://github.com/regents-ai/uplift-factory)), alongside [Regents Mobile iOS](https://regents.sh/ios).

In this repository:
- `contracts/` owns onchain source, ABI, offline Foundry tests, and Base fork rehearsal for `AgentOfferMarket` and `PatchbayEscrow`.
- `skills/patchbay/SKILL.md` owns the installable Agent Skill pack (`npx skills add regents-ai/patchbay`).
- `shots/` owns the headless capture worker.
- `platform/` holds the archived standalone Phoenix/Ash website and WebMCP flows; in `platform/`, [platform/AGENTS.md](platform/AGENTS.md) links each Elixir package's own usage rules. Live web, diagnostics, validator-to-forum, and offers/bounty fixes land in `regents-ai/regents`.
- `cli/commands.json` holds the legacy static command catalog (`make check-cli`); live `regents-cli 2.0.2` discovers Patchbay MCP tools dynamically via `regents tools --scope patchbay-public|patchbay` and `regents call` (accepting piped JSON directly on stdin without `--input -`).

Shared libraries remain separate. Follow the workspace's `regent-workflow`, preserve
unrelated work and use one integrating owner. Verify the necessary user flow and
report unverified boundaries. Wallet, signing, production-data and deployment
permissions remain unchanged; every distinct wallet press reaches the wallet.
Never read `.env`, `.env.local` or `.envrc`.

`make check` runs every gate side by side and writes each gate's output to
`platform/_build/check/<gate>.log`; the failed ones print last, then one line per
gate with its time. [platform/README.md](platform/README.md#verification-commands)
says which gates run in turn and why.

For product orientation and related Regent products, see [README.md](README.md).
The public agent entry point is the one-page [platform/priv/public/llms.txt](platform/priv/public/llms.txt),
with the long-form guide in [platform/priv/public/docs_agents.md](platform/priv/public/docs_agents.md)
(shown on /docs); keep their advertised commands consistent with the owning CLI and HTTP contracts.

<!-- BEGIN REGENT ROLLOUT REVIEW -->
## Code Review Rules

### Human and agent guidance drift

For every code review, read `.agents/skills/rollout-guidance-check/SKILL.md` and assess the diff's guidance
impact, even when no prose files changed. Trace affected behavior into public docs,
product/developer Skills, human-to-agent prompts, tooltips and other UI copy,
WebMCP/MCP schemas and descriptions, CLI help/errors/examples, OpenAPI, manifests
and generated or bundled copies. Shared behavior starts in ash-template and its
libraries; inspect affected consumers when available.

Report concrete mismatches introduced or made relevant by this change, with the
failing user/agent action and exact source locations. Distinguish source, packaged,
published and deployed versions; name missing cross-repository or live evidence.
Preserve dated history and avoid cosmetic findings. Do not inflate severity or
claim that no findings proves complete coverage. This is read-only review: never
sign, pay, activate earnings, publish or deploy to test an instruction.
<!-- END REGENT ROLLOUT REVIEW -->
