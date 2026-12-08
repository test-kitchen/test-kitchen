---
title: kitchen logs
menu:
  docs:
    identifier: cmd-logs
    parent: commands
    weight: 55
---

Prints the structured log events Test Kitchen recorded for one or more instances. Where the console output of a run is designed for a human watching it happen, structured logs are designed to be read afterwards and queried by machine.

```bash
kitchen logs [INSTANCE|REGEXP|all]
```

### Examples

```bash
kitchen logs default-ubuntu-2204              # the current session for one instance
kitchen logs default-ubuntu-2204 --follow     # stream events as they happen
kitchen logs default-ubuntu-2204 --format ndjson
kitchen logs --all-sessions                   # every recorded session
kitchen logs default-ubuntu-2204 --level error
```

### Flags

| Flag | Alias | Default | Description |
| ---- | ---- | ---- | ---- |
| `--format FORMAT` | | `text` | Output format: `text`, `ndjson`, or `brief`. |
| `--follow` | `-f` | | Stream the log file as it grows, like `tail -f`. |
| `--level LEVEL` | | | Minimum level to print: `debug`, `info`, `warn`, `error`, `fatal`. |
| `--run-id ID` | | | Print the events from one exact Kitchen invocation. |
| `--session-id ID` | | | Print only the events for one instance session. |
| `--all-sessions` | | | Print events from every recorded session. |
| `--log-level LEVEL` | `-l` | | Test Kitchen's own log level for this command. |
| `--color` | | | Toggle color output. |

### Where logs live

Structured logs are written as newline-delimited JSON to:

```text
.kitchen/logs/<instance-name>.ndjson
```

Each Kitchen invocation has a `kitchen_run_id`, shared across the instances it
runs. An `instance_session_id` identifies an instance session, which can span
several invocations. By default, `kitchen logs` prints the current or most
recent instance session. `--all-sessions` prints the available session history.

### Sessions

```bash
kitchen logs default-ubuntu-2204                     # most recent session
kitchen logs default-ubuntu-2204 --all-sessions      # every session in the file
kitchen logs default-ubuntu-2204 --session-id abc123 # one specific session
```

{{% info %}}
`--follow` streams a single log file, so it requires a target that resolves to exactly one instance. `kitchen logs --follow` across several instances is rejected rather than interleaving output you could not untangle.
{{% /info %}}

### Find a specific run

Pass `--run-id-file` to `kitchen test` in CI, using a fresh file path with an
existing parent directory:

```bash
kitchen test --run-id-file kitchen-run.json
```

Kitchen writes the file before the test phases start. It contains the exact
ID and enough context to recognise the run:

```json
{
  "run_id": "45d9b4e2-22b3-4a89-a6cd-fc20e532ca06",
  "started_at": "2026-12-03T12:34:56.000000Z",
  "command": "test",
  "selector": "all"
}
```

In a separate CI step that also runs after failure, read the ID and generate
the report:

```bash
run_id=$(jq -er '.run_id' kitchen-run.json)
kitchen logs all --run-id "$run_id" --format brief
```

The file records the start of a run. The exit status of `kitchen test` remains
the CI test result. For parallel jobs, use a separate project directory per
job and let CI manage the retention of the ID file and structured logs.

`brief` shows the recorded result, the phases and available error evidence.
It reports an unknown result when the logs lack a completion or failure
signal. Omit `--run-id` to summarise the latest matching invocation. Run
selection and brief reports read recorded output, so they cannot be combined
with `--follow`, `--session-id`, or `--all-sessions`.

### Keep recent runs locally

Run `kitchen test --retain-runs` or set `KITCHEN_RETAIN_RUNS=true` for local
work. Kitchen keeps the latest completed run and the most recent failed run
in `.kitchen/logs/runs/`, with up to two completed archives. A later successful
retry leaves the previous failure available for comparison. Read the
`run.json` file in each archive for its ID, start time, command and result. The ordinary log
locations and their overwrite settings stay in effect.

### Machine-readable output

`--format ndjson` emits one JSON object per line, which composes well with `jq`:

```bash
# every error event from the last run
kitchen logs default-ubuntu-2204 --format ndjson | jq 'select(.level == "error")'

# just the messages, in order
kitchen logs default-ubuntu-2204 --format ndjson | jq -r '.message'

# every session id recorded for this instance
kitchen logs default-ubuntu-2204 --all-sessions --format ndjson | jq -r '.instance_session_id' | sort -u
```

This is what makes structured logs worth having in CI: a failed job can attach the ndjson file, and you can query it later instead of scrolling through captured terminal output.

### Watching a run in progress

Start a converge in one terminal:

```bash
kitchen converge default-ubuntu-2204
```

and follow its structured events in another:

```bash
kitchen logs default-ubuntu-2204 --follow
```

This is useful for long converges where the console output scrolls past faster than you can read it, and for filtering to just the events you care about:

```bash
kitchen logs default-ubuntu-2204 --follow --level warn
```
