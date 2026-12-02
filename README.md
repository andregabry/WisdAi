# WisdAI — AI-assisted development and local voice research

> **Status:** Active development and technical evaluation. This repository is not presented as a finished, commercially released product.

WisdAI is a project exploring AI-assisted software-development workflows and a macOS-oriented voice assistant experience. The repository contains a Codex-derived codebase alongside design notes, experiments and acceptance criteria for voice interaction.

## What this repository demonstrates

- **AI tooling evaluation:** studying an existing coding-agent codebase and documenting potential integration boundaries.
- **Voice-system architecture:** comparing speech recognition, voice activity detection, inference and speech synthesis options.
- **Performance engineering:** defining latency and hardware targets, recording benchmarks and distinguishing experiments from validated results.
- **Security and product thinking:** documenting risks, licensing considerations and acceptance criteria before claiming readiness.

These are areas of investigation and implementation work; the existence of a design document does **not** mean every feature has been shipped.

## Repository map

| Path | Purpose |
| --- | --- |
| [`codex/`](codex/) | Codex-derived source tree. Review its own README, license and notices for upstream attribution and build instructions. |
| [`docs/voice/architecture.md`](docs/voice/architecture.md) | Voice architecture and proposed components. |
| [`docs/voice/current-implementation-audit.md`](docs/voice/current-implementation-audit.md) | Implementation audit and known gaps. |
| [`docs/voice/progress.md`](docs/voice/progress.md) | Recorded progress and remaining work. |
| [`docs/voice/benchmarks.md`](docs/voice/benchmarks.md) | Benchmark notes and measurement context. |
| [`docs/voice/acceptance-criteria.md`](docs/voice/acceptance-criteria.md) | Criteria for evaluating readiness. |
| [`docs/voice/security.md`](docs/voice/security.md) | Security considerations. |
| [`docs/voice/licensing.md`](docs/voice/licensing.md) | Licensing and third-party considerations. |

## Start here

1. Read the [implementation audit](docs/voice/current-implementation-audit.md) to understand what has actually been implemented.
2. Review the [architecture](docs/voice/architecture.md) and [implementation plan](docs/voice/implementation-plan.md) for intended behavior.
3. Compare [benchmarks](docs/voice/benchmarks.md) against [acceptance criteria](docs/voice/acceptance-criteria.md).
4. For source-code setup and tests, consult [the Codex subtree documentation](codex/README.md); do not assume the voice research documents describe a runnable, integrated product.

## Engineering approach

The work emphasizes explicit requirements, architecture decisions, controlled experiments, measured performance and verification. AI coding assistants may be used in implementation; technical decisions, requirements and validation should be assessed independently.

## Upstream attribution

The `codex/` directory includes source derived from the Codex project. Its original authorship, license and notices must be respected. This repository should **not** be interpreted as claiming original authorship of the upstream Codex codebase. Refer to [upstream notices](codex/NOTICE) and [license](codex/LICENSE).

## Portfolio note

This README describes the repository conservatively. For feature readiness and reproducible evidence, use the linked audit, progress and benchmark documents rather than promotional claims.
