---
title: Current Driver Contract
menu:
  docs:
    parent: reference
    weight: 20
---

This page records the current Test Kitchen driver contract. It describes how
Kitchen uses drivers today, including behavior that exists because of the Ruby
base classes and current implementation details.

This is not a redesign of the driver API. It is a snapshot of the current state
so future work can make the contract clearer.

## How Kitchen loads drivers

Drivers are Ruby plugins. Kitchen loads a driver by calling
`Kitchen::Driver.for_plugin(name, config)`, which delegates to the shared plugin
loader.

For a driver named `example`, Kitchen expects to be able to require:

```text
kitchen/driver/example
```

and find a class under `Kitchen::Driver`, such as:

```ruby
module Kitchen
  module Driver
    class Example < Kitchen::Driver::Base
    end
  end
end
```

Kitchen initializes the driver with a config hash:

```ruby
driver = Kitchen::Driver::Example.new(config)
```

Kitchen then finalizes it with the instance before actions run:

```ruby
driver.finalize_config!(instance)
```

## Methods Kitchen calls

The current core lifecycle calls these driver methods:

```ruby
create(state)
destroy(state)
```

Kitchen also calls these methods from explicit commands:

```ruby
package(state)
doctor(state)
```

`Kitchen::Driver::Base` provides no-op defaults for `destroy`, `package`, and
`doctor`. Its default `create` only supports the legacy `pre_create_command`
behavior.

Although some older code and examples mention driver `setup` and driver
`verify`, Kitchen does not currently call driver `setup` or driver `verify`.
The instance `setup` action is empty, and verification is handled by the
verifier.

### Publishing

Implement `publish(state)` to opt a driver in to `kitchen publish` and `kitchen build`.
Kitchen passes the state of a successfully verified source. The hook must leave
the source available, raise an error if publication fails, and return only once
the artifact is ready. Kitchen does not write changes to the supplied state back
to the state file. The build command destroys the source after the hook succeeds.

Drivers may share implementation between this hook and `package(state)` when the
packaging operation meets the same requirements.

### Release status

After publishing, a driver can implement `release_status(artifact_id)` to
expose a read-only report through
`kitchen publish status` and the TUI. Return a hash with symbol keys and these
fields. Use lowercase strings for status and severity.

| Field | Keys |
| --- | --- |
| `artifact` | Required `id`. Optional `type`, `location`, `status`, `visibility`, `sharing_targets` (an empty array means owner only), and `sharing_error`. |
| `scan` | Required `status` (`completed`, `in_progress`, `failed`, `not_scanned`, or `unknown`). Optional `provider`, `id`, `started_at`, `completed_at`, `findings_at` (when the reported findings were assessed), `reason`, `history_error`, `findings_status` (`available`, `pending`, or `unavailable`), and `findings_error`. |
| `findings` | An array of finding hashes, empty for a completed scan with zero findings, or `nil` when findings are unavailable. Each finding has `severity` (`critical`, `high`, `medium`, `low`, `informational`, or `unknown`) and optionally `id`, `title`, numeric `score`, `score_source`, `first_observed_at`, `last_observed_at`, `updated_at`, `advisory_url`, `package_group`, `affected_packages`, `package_list_truncated`, boolean `fix_available`, and `fixed_version`. |

Use UTC ISO 8601 strings for timestamps and retain provider precision. Omit
unknown optional values or return `nil`. A score of `0.0` is a reported
score. Return each finding individually so display code can filter by score,
severity, or date before grouping by remediation.

Use the configured account and credentials to read the requested artifact.
The method must not start scans, change permissions or require a live build
instance.

## State

Every driver action receives a mutable `state` hash:

```ruby
def create(state)
  state[:hostname] = "192.0.2.10"
end
```

Kitchen reads this hash from the instance state file before the action and
writes it back after the action. Drivers commonly use it to persist resource
identifiers and connection details that transports later consume.

Kitchen also writes `last_action` and `last_error` around lifecycle actions.

## What the base class provides

Drivers normally subclass `Kitchen::Driver::Base`. The base class provides:

* configuration defaults and validation helpers
* `finalize_config!(instance)`
* access to `instance`
* hash-like config lookup with `[]`
* diagnostics through `diagnose` and `diagnose_plugin`
* logging helpers such as `debug`, `info`, `warn`, and `error`
* shell-out support through `run_command`
* plugin metadata helpers such as `plugin_version` and
  `kitchen_driver_api_version`
* `no_parallel_for` support for serialized actions

The shared configuration helper expands paths, runs deprecation checks,
validates required config, and loads dependencies during finalization.

## Failure behavior

Drivers should raise `Kitchen::ActionFailed` for expected action failures.

When an action raises `Kitchen::ActionFailed`, Kitchen records the failure in
state, logs the detailed error, preserves the previous successful lifecycle
state, and raises `Kitchen::InstanceFailure` for the user-facing command.

Unexpected exceptions are wrapped by Kitchen as action failures.

## Current rough edges

The current driver contract is broader and less precise than the live lifecycle
requires. In particular:

* `setup` and `verify` appear in some older driver-oriented behavior but are not
  called as driver actions today.
* Drivers may interact with `instance.transport` directly, as built-in proxy and
  exec-style drivers do.
* Drivers write arbitrary keys into shared instance state, and those keys may be
  interpreted later by transports or other plugins.

Future work should make the driver contract explicit, reduce reliance on
shared mutable state, and clarify which responsibilities belong to drivers
versus transports and other plugin types.

## Managed VM lifecycle

Drivers can opt in by implementing `managed_vm_adapter` and returning an
adapter. Kitchen resolves it once per transition. A driver that returns
`nil` uses the current `create(state)` and `destroy(state)` path.
Adapter selection runs before the lock is acquired. Leave instance state
reads and provider operations to the adapter methods.

See [Managed VM Lifecycle]({{< relref "managed-vm-lifecycle" >}}) for the
create and destroy sequence Kitchen runs.

### Implement the driver adapter

Participating drivers implement `with_instance_lifecycle { ... }` to hold a
cross-process lock for the project and instance. Acquire it before yielding
exactly once, return the block result, and release it if the block raises.
The block starts before Kitchen reads instance state and includes lifecycle
hooks and state updates. A lifecycle hook must avoid re-entering the same
locked instance. Standalone commands such as `package` and `doctor` do not
use the wrapper.

The adapter implements these operations:

| Method | Contract |
| --- | --- |
| `recover(state)` | Convert existing driver state into a VM record, or return `nil` if there is no recoverable VM or associated resource. Raise `Kitchen::ActionFailed` if existing state needs manual reconciliation. |
| `prepare(state)` | Return a fresh recovery locator before performing any operation that can create the VM. |
| `lookup(reference, confirmed:, record:, timeout:)` | Make one observation within the remaining `timeout` in seconds. Return a stable ID as a nonempty string for a confirmed match, `:absent` for confirmed absence, or `:replay` when a pending create can safely repeat the same request. Return `:uncertain` or `[:uncertain, "reason"]` to request another check. Raise `Kitchen::ActionFailed` when the operator needs to intervene. A `nil` result ends the attempt as unresolved. |
| `create(record) { ... }` | Create or safely repeat registration of the VM described by the record. Return a confirmed stable ID if the provider supplies one, or `nil` so Kitchen can recover it by locator. |
| `start(id, record, state) { ... }` | Start an owned VM as needed and prepare the guest. Store connection details in instance state. |
| `remove(id, record) { ... }` | Stop and delete the VM by ID as needed. Return `:absent` if the provider confirmed deletion. Otherwise Kitchen checks for confirmed absence afterwards. |
| `cleanup(record) { ... }` | Release the associated resources for that record. Return normally when cleanup is complete. Raise an expected failure if it needs to be retried. |

A record has a driver-supplied `:locator` and, once confirmed, an `:id`.
Kitchen records confirmed removal before asking the driver to clean up.
Kitchen treats the saved guest connection as unavailable during teardown
and until a subsequent create successfully prepares a guest.
Drivers may store associated resources and other progress under `:data`.
Use YAML-safe values with string or symbol hash keys. Keep resource information
with its VM record so a later create can preserve older cleanup work. Kitchen
identifies its top-level `:managed_vm` record by a schema marker. Legacy
drivers can keep using their existing state keys. Before adopting the
protocol, clean up any legacy instance already using `:managed_vm` with
the previous driver. The operations that receive a block
can call it to save record changes before a side effect. Update the record
before yielding and stop the operation if that save raises.

When `confirmed:` is true, use the stable ID for lookup even if the display
name has changed. When it is false, use the recovery locator and reject
ambiguous matches. Drivers translate provider responses into these signals.
Kitchen waits one second between observations, for up to 30 seconds per
lookup phase, when the driver reports uncertainty or the same VM is still
visible after deletion.
An empty or failed inventory query alone is insufficient evidence for
`:absent`. Likewise, report `:replay`
only when the original request can be repeated without creating another VM.
Make cleanup safe to call again after interruption.

Use `Kitchen::ActionFailed` for expected conditions and give the operator a
plain explanation and a concrete check or fix. Kitchen adds the instance
name and the command to retry.

## Protect credentials in diagnostics

Declare sensitive configuration paths on the plugin class. Paths are
relative to the plugin's configuration and match whole fields, including
fields in arrays of mappings.

```ruby
sensitive_config "credentials.signing_material"
```

Call `Kitchen.register_secret(value)` before a resolved credential can
appear in a command, provider response, or error. Register each new value when
a credential rotates. Kitchen masks subsequent occurrences in diagnostics for
the current run. Keep delivering the original value to the provider or
transport.

Use the loader section of `kitchen diagnose --all` to see configured
values and the instance section to see computed values. A driver can report a
profile, endpoint, credential source, or safe fingerprint from its
`diagnose` method. Streamed output is checked one record at a time.
Existing logs and run history keep their original contents.
