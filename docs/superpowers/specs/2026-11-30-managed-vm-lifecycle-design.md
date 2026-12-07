# Managed VM lifecycle

## Goal

After an interrupted create or destroy, the next Kitchen run can continue
working on the original VM. Kitchen provides the same create and destroy
entry points and saved-state guarantees for participating drivers. Each driver
implements the operations for its platform.

## Driver contract

Kitchen selects the configured driver through its existing plugin loader.
A driver explicitly opts in to the managed VM protocol. Core dispatches
create and destroy to a shared lifecycle and calls the driver's operations
to prepare a recovery locator, look up the VM, create or register it, start
and prepare the guest, remove the VM, and clean up associated resources.
These are responsibilities. Method names and signatures are implementation
choices.

The driver interprets provider responses. For a lookup it can report a
confirmed VM with a stable ID, confirmed absence, or an unresolved result.
For a repeated create request it can also establish that the provider will
safely repeat the original request. Core owns the polling and deadline.
The driver reports uncertainty for a temporary unknown result and raises
an actionable error when the operator must intervene. A deadline expiry
leaves the result unresolved. Core retains the saved progress and reports
the action failure through its usual failure path.

Drivers own hypervisor commands, VM identity and evidence, box preparation,
power operations, guest readiness and associated resource cleanup. Core
treats driver identifiers as opaque. UTM stays a standalone plugin.

## Create

1. For a new VM, obtain and save a driver-supplied recovery locator before
   issuing an operation that can create or register the VM.
2. On retry, check the saved locator or confirmed ID first. If the original
   VM is found, continue with that VM. If a create may have been issued,
   repeat it only on confirmed absence or when the driver can safely repeat
   the original request. Kitchen checks again on uncertainty until the
   deadline, then ends the attempt and keeps the saved information.
3. Save the confirmed stable ID before starting the VM. A planned ID is a
   locator until the driver confirms ownership. If the provider returns a
   confirmed ID before inventory catches up, save it before waiting.
   After confirmation, look up the VM by that ID, including after a rename.
4. Start the VM and complete guest setup as needed. Record create as
   successful only after the driver completes the action.

An instance checkpoint must survive abrupt termination after the save
returns. Replacing an existing checkpoint must leave a readable old or new
record if the process stops during the write. A failed save blocks the next
operation and preserves the last successful lifecycle action.

## Destroy

Resolve the VM using its confirmed ID or, for an unfinished create, the
saved recovery locator. The driver manages power-off, deletion and
verification that the VM is gone. When deletion may have succeeded despite
an error, a later destroy can check the same VM and proceed to cleanup once
absence is confirmed.

Keep the identity and any information needed for cleanup until the driver
confirms absence and completes cleanup. The driver makes cleanup safe to
repeat if an interruption follows deletion or partial cleanup. Kitchen
removes the state file after successful destroy.

An unfinished destroy does not impose a general block on later commands.
Each command checks the evidence it needs. The create retry rules still
apply. Before teardown can stop or delete the VM, Kitchen marks its saved
guest connection unavailable. Guest actions with an unavailable connection
report how to reconnect instead of using a potentially stale address.
Saved information needed for recovery or cleanup is retained. If create
proceeds while prior cleanup remains, it must preserve that information
separately from the new VM's identity.

When a lifecycle action needs manual intervention, the CLI names the
Kitchen instance and failed action, explains the problem in plain English,
and tells the operator what to check or fix before retrying. Expected
lifecycle failures show no stack trace in terminal output.

Example for an unresolved registration during destroy:

> Kitchen could not destroy default-ubuntu. The hypervisor did not confirm
> whether this instance's VM is still registered. Check the VM in the
> hypervisor, then retry `kitchen destroy default-ubuntu`.

## Coordination and compatibility

Participating drivers supply a cross-process lock for the same instance.
Use the transition boundary in
[#2153](https://github.com/test-kitchen/test-kitchen/pull/2153) so the lock
covers the first state read, action selection, lifecycle hooks, all state
writes, and removal of the state file. Release it on failure as well as on
success.

Drivers using the current contract keep their existing call signatures,
state and lifecycle behaviour. Adopting drivers must be able to read their
existing saved state, including state from an interrupted action. If the
old state cannot establish ownership or absence, retain it and report that
the operation needs reconciliation. Validate the protocol with UTM and
Parallels before migrating existing drivers one at a time.

## Acceptance

Run the same behavioural cases against both participating drivers using
their own platform fixtures. Use core tests to verify dispatch, persistence,
action results and compatibility.

| Case | Expected result |
| --- | --- |
| Interrupted after create is issued and before the stable ID is saved | Retry finds the original VM by the recovery locator and saves its ID before boot. |
| Driver supplies a planned UUID before registration | The UUID is treated as a locator until the driver confirms registration. |
| Registration appears after the first lookup | Kitchen polls through uncertainty and issues no duplicate create. |
| Lookup expires, is ambiguous, or fails | Kitchen keeps recovery information and issues no duplicate create or destructive cleanup based on that result. |
| A save fails before create or boot | Kitchen skips that operation and retains the last successful action. |
| Managed VM is renamed after its ID is saved | Subsequent operations still target the same ID. |
| Deletion succeeds and cleanup fails | A second destroy confirms absence, finishes cleanup and then clears state. |
| A subsequent action follows an unfinished destroy | Kitchen applies that action's checks without requiring a successful destroy first. |
| A guest action follows VM deletion or an incomplete replacement create | Kitchen does not use connection details for the previous VM. |
| A lifecycle failure needs manual intervention | The CLI names the action and instance, gives a concrete next step, and prints no stack trace. |
| Two commands target the same instance | The second command reads state after the first releases the lock, including after a failed action. |
| A legacy driver or saved instance has no protocol data | The legacy driver path behaves as before. An adopting driver reads its old state and retains it if the evidence is inconclusive. |

## Follow-up contracts

These requirements extend the lifecycle design. Create and destroy can ship
before drivers support the optional operations below. Core owns command
dispatch, project targeting, capability checks, and result presentation.
Drivers advertise supported operations and translate platform actions and
observations into results Kitchen can use.

| Gap | Contract and acceptance |
| --- | --- |
| VM-01 — Create, live state and destroy | Create a real VM, verify that the backend reports it running, and use its stable ID to address it after a rename. Destroy it and verify that the backend confirms removal. Exercise stale local state separately from the create and destroy run. |
| VM-02 — Halt, reload and reboot | Core defines halt, guest reboot and reload. Halt stops the existing VM, reboot restarts its guest, and reload restarts the existing VM while applying supported configuration changes. Drivers report what they can change while the VM is stopped and perform the backend actions. Verify that guest disk data survives and supported changes take effect. |
| VM-03 — Suspend and resume | Core dispatches the same operations across supporting drivers. The backend preserves and resumes guest execution state. Verify that a guest process continues after resume. An unsupported operation produces a clear result before any backend mutation. |
| VM-04 — Snapshots | Core defines save, list, restore and delete. Drivers return stable snapshot IDs scoped to the owning VM. UTM implements the first slice. Verify listing, restoration of a changed guest, and deletion by ID. Snapshot-backed cloning is a later consumer of the same identity. |
| VM-05 — Targeting and parallel create | Core owns suite and platform selection and scheduling, and honours `no_parallel_for :create`. Drivers isolate resources by instance. Verify that targeting one instance leaves its siblings alone. For drivers that support parallel create, verify that two selected instances can start concurrently from the same image without sharing mutable VM resources. For drivers that declare serial create, verify that the creates run one at a time. |
| VM-06 — Project status and provider inventory | Core lists configured project instances and distinguishes saved lifecycle state from live backend evidence. Unknown or unavailable remains distinct from confirmed absence. Optional host inventory is read-only and delegates to an explicitly selected provider. Verify that an inventory request calls only that provider and that its records never become project instances or teardown targets. |

The existing `kitchen list --live` path is the starting point for project
status. Command names and flags for the new operations and cross-provider
inventory aggregation remain open. Mutating operations on the same
instance use the lifecycle transition boundary.

Before reload, snapshot restore, or another operation that can invalidate
guest connection details, Kitchen saves that the connection is unavailable.
Kitchen makes it available again only after the driver confirms the guest
of the managed VM is reachable and supplies current connection details.
If the operation fails or is interrupted, Kitchen retains the VM identity
and recovery information and keeps the connection unavailable until the
guest is confirmed again.

| Case | Expected result |
| --- | --- |
| Reload or snapshot restore changes the guest address while preserving the VM ID | Kitchen keeps the VM ID and uses the refreshed details for subsequent `login`, `exec`, remote hooks, and transport probes. |
| Reload or snapshot restore fails or is interrupted before confirming the guest | Kitchen retains recovery information. Guest operations and probes skip the stale address and report that the connection is unavailable. |

Core resolves a box catalogue entry for the selected driver and host
architecture, owns version constraints and update reporting, and keeps
existing instances on their resolved version. Drivers prepare and consume
the resolved artifact. Acceptance includes deterministic selection and an
update check that leaves the existing selection intact.

## Release sequencing

4.3.0 is the preferred target. Its open
[release PR](https://github.com/test-kitchen/test-kitchen/pull/2156) was
prepared for pinned remote box archives. The lifecycle hook has a separate
core review and the
[Parallels linked-clone candidate](https://github.com/test-kitchen/kitchen-parallels/pull/23)
requires a release with that hook. The managed VM protocol uses the same
transition boundary. If 4.3.0 ships first, target the following release
with the hook and verification in place.

See [ADR 0007](../../adr/0007-dispatch-instance-lifecycle-through-a-common-driver-protocol.md)
and [ADR 0008](../../adr/0008-require-driver-evidence-before-retrying-vm-operations.md)
for the trade-offs.
[ADR 0009](../../adr/0009-define-shared-vm-capabilities-in-core.md) covers the
follow-up contracts.
