# 8. Require driver evidence before retrying VM operations

Date: 2026-11-30

## Status

Proposed for Test Kitchen maintainer review

## Decision

Under the [common driver lifecycle protocol](0007-dispatch-instance-lifecycle-through-a-common-driver-protocol.md),
the driver turns one provider observation into a generic signal. Kitchen
owns the polling interval and deadline, including the decision to stop and
ask the operator to intervene. The driver limits each lookup to the
remaining time supplied by Kitchen. Kitchen permits a new create attempt
only when the driver confirms the VM is absent or can safely repeat the
original request without creating another VM. Kitchen retains recovery
information until the driver confirms the
VM is gone and associated cleanup has succeeded. A lookup timeout, ambiguous
match or inventory error leaves the outcome unresolved.

Keeping retry timing in Kitchen gives providers the same recovery behaviour.
The driver uses its knowledge of the provider to distinguish a temporary
unknown result from confirmed absence or a problem the operator must fix.

Before calling the driver operation that can create a VM, Kitchen saves a
driver-supplied recovery locator. Before calling the operation that boots the
VM, Kitchen saves the identity the driver confirmed. A failed save stops the
next operation. Neither save advances the last successful Kitchen action.

The driver may know an identifier before registration. The saved state must
distinguish that planned identifier from the confirmed identity of a VM.
After confirming identity, the driver resolves the VM by its stable ID even
if its display name changes.

An unfinished destroy leaves subsequent commands available. Each command
applies its own checks, including the evidence required to create a VM.
When manual intervention is needed, the CLI names the instance and failed
action, explains what to check or fix, and omits the stack trace for the
expected lifecycle failure.

## Consequences

A provider can accept a create request before its inventory shows the new VM.
Treating an empty result as final could create a duplicate or allow cleanup to
remove resources belonging to the first VM. Retaining state allows a later
retry to check the original operation and finish any remaining cleanup.
