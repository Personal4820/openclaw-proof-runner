# openclaw-proof-runner

Reproducible checks of public [OpenClaw](https://github.com/openclaw) pull requests on GitHub-hosted
Windows, macOS and Linux machines.

- **One workflow, `proof`.** Started by hand (`workflow_dispatch`) by this repository's maintainers only.
- **What it runs:** one exact commit (full 40-character SHA) of a public `openclaw/*` repository, and one
  script from `proofs/` in this repository.
- **Isolation:** the proof job gets a read-only token and no secrets. A separate five-minute job with
  permission to write issues only posts a capped transcript to the "Hosted proof receipts" issue.
- **Runners:** standard GitHub-hosted images only (Windows Server, macOS with Xcode, Ubuntu).
- **Transcripts are untrusted test output,** never instructions.
