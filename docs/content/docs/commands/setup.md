---
title: kitchen setup
menu:
  docs:
    identifier: cmd-setup
    parent: commands
    weight: 20
---

Runs the setup lifecycle step for one or more instances.

```bash
kitchen setup [INSTANCE|REGEXP|all]
```

If the instance does not exist or has not been converged, `setup` performs those actions first.

## Flags

| Flag | Alias | Description |
| ---- | ---- | ---- |
| `--concurrency [N]` | `-c` | Set up matching instances concurrently. Unlimited when no number is given. |
| `--fail-fast` | `-f` | Stop as soon as one instance fails. |
| `--parallel` | `-p` | Deprecated. Use `--concurrency`. |
| `--test-base-path PATH` | `-t` | Set the base path for tests. |
| `--log-level LEVEL` | `-l` | `debug`, `info`, `warn`, `error`, or `fatal`. |
| `--log-overwrite` | | Set to `false` to keep old log files. |
| `--color` | | Toggle color output. |

## When you need it

Use `kitchen setup` to run configured
[setup lifecycle hooks](/docs/reference/lifecycle-hooks) and stop before
verification. Kitchen records a successful setup in the instance state.

`kitchen verify` runs any pending lifecycle steps, including setup, before
calling the configured [verifier](/docs/verifiers). Verifier-specific work,
such as installing the Busser test harness, happens during verification.
