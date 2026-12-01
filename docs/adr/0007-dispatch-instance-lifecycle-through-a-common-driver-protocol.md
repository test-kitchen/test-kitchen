# 7. Dispatch instance lifecycle through a common driver protocol

Date: 2026-11-30

## Status

Proposed for Test Kitchen maintainer review

## Context

[ADR 0003](0003-record-current-driver-contract.md) records the Ruby driver
contract. Drivers that create or register a VM can need to save progress before
the action returns. UTM and Parallels handle this in their own code today while
using different ways to identify and control their VMs.

## Decision

Kitchen dispatches instance creation and destruction through a common, pluggable
driver lifecycle protocol. Core owns the call site, dispatch and shared
state-persistence semantics. Each participating driver implements the operations
for its platform and interprets its own platform's evidence. Driver selection
uses Kitchen's plugin mechanism. UTM remains a standalone plugin.

Existing drivers keep their current entry points and behaviour. Participation in
the new protocol is opt-in. Use UTM and Parallels to validate the contract before
migrating existing drivers individually.

## Core create and destroy workflow

![Flowchart of Kitchen core dispatching create and destroy, saving progress, handling uncertain outcomes, and releasing the instance lock](../static/images/managed-vm-lifecycle-flowchart.png)

Kitchen selects the configured driver and dispatches to its existing entry
points or the opt-in lifecycle. In the opt-in path the driver holds the
instance lock while Kitchen reads and updates state. Create saves a recovery
locator and then the confirmed VM ID before boot. Destroy resolves the VM,
confirms removal, and clears state after cleanup. Kitchen checks again when
the driver reports uncertainty. If the outcome stays unresolved through
the retry deadline or cleanup fails, Kitchen keeps saved progress and
reports the next step. The driver
releases the lock after state updates and lifecycle hooks.

The [core lifecycle reference](../content/docs/reference/managed-vm-lifecycle.md)
describes the workflow in text. The
[driver contract](../content/docs/reference/current-driver-contract.md)
defines the operations implemented by plugins.

## Consequences

Centralising platform operations in core would couple Kitchen to provider
commands and identity rules. Leaving all coordination in drivers would require
each driver to reproduce Kitchen's state guarantees. A shared protocol gives
both drivers the same calling point and persistence semantics while allowing
each to implement registration, recovery lookup, power operations and teardown.

The transition hook proposed in
[#2153](https://github.com/test-kitchen/test-kitchen/pull/2153) provides the
boundary for a participating driver's cross-process instance lock. The lock
starts before Kitchen reads saved state to choose actions and lasts through
the final state write or removal. This makes a lookup followed by a create
safe from another Kitchen process acting on the same instance. The hook
retains its separate review because it wraps the whole transition path.
The driver lifecycle protocol is also independent of the
[external provisioner protocol](0002-use-an-external-provider-protocol-for-provisioners.md).
[ADR 0008](0008-require-driver-evidence-before-retrying-vm-operations.md) records
the retry rules.
