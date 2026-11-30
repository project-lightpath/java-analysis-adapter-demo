# Lightpath java-analysis-adapter — live demo

One command analyzes a **real Spring Boot banking application** (the
[Lightwell example][tssc] — 80 source files, 104 runtime dependencies)
and answers the question security teams actually ask:

> *A CVE lands in a library method. Which production entrypoints reach
> it — and how sure are you?*

```bash
./run-demo.sh
```

Requires a JDK 17+, `git`, and `python3` (maven is bootstrapped
automatically). First run fetches and builds two public repositories
(the adapter and the demo application); later runs are incremental.
A container path is provided below.

[tssc]: https://github.com/project-lightpath/tssc-validated-pattern

## What you will see

The adapter scans the application's source with the **real javac
compiler** (not regexes), enriches the call graph with the framework's
runtime semantics, and emits two artifacts:

1. **Fact sets** — 3,700+ provider facts (call edges) and 270+
   framework facts, each carrying a certainty grade
   (`definite` / `possible` / `unresolved`).
2. **The reachability answer** — for each attested symbol, every
   reverse chain to a production entrypoint, **per edge, with
   certainty**:

```
SYMBOL: ...SimpleJpaRepository#save  (a Spring Data library method)
  chain:
    delegated_implementation  definite   SimpleJpaRepository#save <- AccountRepository#save
    declared_invokes          possible   AccountRepository#save   <- AccountService#create
    invokes                   definite   AccountService#create    <- AccountController#create
    ROOT: external HTTP POST /api/accounts (possible)
  ... 24 chains total, through the account, audit, and transfer flows
```

Paths that dead-end are **reported, not hidden**: the summary counts
`unterminated` branches (callers no entrypoint reaches — e.g. an
internal service nothing invokes), so "no" is an answer with evidence,
not an empty result.

## Why this is not a code graph

Tools that index code (ASTs, LSP references, "graphify"-style code
maps) see syntax. They cannot see the **framework's inversion of
control** — and the demo output shows that layer explicitly:

| Framework fact (this demo, real app) | Count | What a code graph does |
| --- | --- | --- |
| `dependency_injection` — which bean is wired into which constructor | 32 | sees a field; cannot know what the container injects |
| `delegated_implementation` — Spring Data's guaranteed backing (`SimpleJpaRepository`) behind each repository interface | 102 | sees an interface; cannot know the runtime implementation |
| `generated_implementation` — framework-generated proxies/fragments | 102 | not present in source at all |
| `proxy_dispatch` | 10 | not present in source at all |
| `framework_entrypoint` — routes, listeners, scheduled tasks, `main` | 20 | a method like any other; no notion of framework invocation |
| `lifecycle_callback` | 5 | — |

The reachability chains are built **on** this layer: the walk from
`SimpleJpaRepository#save` to `POST /api/accounts` crosses the IoC
seams a code graph cannot cross — interface dispatch it cannot prove
is graded `possible` (`declared_invokes`), and the framework's
guaranteed delegation is graded `definite`. Nothing is guessed up.

## The certainty contract

- **`definite`** — proven (compiler semantics, or a framework guarantee).
- **`possible`** — real but unproven at the source level (e.g. which
  implementation an interface call dispatches to).
- **`unresolved`** — abstained; the adapter says what it could not
  resolve instead of fabricating.

A chain with all edges `definite` and a chain containing `possible`
edges are **different answers**, kept distinct end-to-end. The
adapter's primary design rule is *never fabricate a `definite`* —
abstention is always the safe direction.

## Try it on your own application

`run-demo.sh` is a thin driver around three inputs you can repoint:

| Input | What it is |
| --- | --- |
| `context.template.json` | the analysis handoff: source roots, compiled classes, dependency classpath, framework metadata (paths are rendered by the script) |
| `attestation-manifest.json` | the signed public symbols to answer for — class + method + JVM descriptor, or a bare entry point |
| your application | any Maven-built JVM project: build it, point the context at its `src/main/java` + `target/classes` + dependency classpath |

## Container path

```bash
./run-demo.sh          # once: materializes adapter/ and app/ checkouts
podman build -t adapter-demo .   # or: docker build -t adapter-demo .
podman run --rm adapter-demo     # or: docker run --rm adapter-demo
```

## Repository layout

| File | What it is |
| --- | --- |
| `run-demo.sh` | fetch → build → analyze → print |
| `context.template.json` | the VPE analysis-context handoff (rendered with real paths) |
| `attestation-manifest.json` | the ADR-0057-shaped symbol manifest |
| `Dockerfile`, `run-in-container.sh` | the container path |
| `out/` (gitignored) | facts.json, reachability.json, rendered context |
| `adapter/`, `app/` (gitignored) | fetched checkouts of the adapter and the demo application |
