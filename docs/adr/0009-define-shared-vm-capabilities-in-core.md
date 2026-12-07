# 9. Define shared VM capabilities in core

Date: 2026-11-30

## Status

Proposed for Test Kitchen maintainer review

## Decision

Core owns project-scoped status, target selection, CLI dispatch, box
catalogue resolution and version policy. Supported drivers report live
backend state, stable resource identifiers and capabilities. An optional
host inventory request selects one provider explicitly. Its records are
for inspection and confer no ownership over the listed VMs.

Core defines shared contracts for halt, reload, reboot, suspend, resume
and snapshot operations. Drivers perform the backend actions and report
their results. Capabilities are optional so a backend can participate in
the managed VM lifecycle without supporting every operation. UTM is the
first driver to implement the snapshot contract in a follow-up slice.

## Consequences

Projects get consistent targeting and command behaviour across drivers.
Providers can keep their own power and snapshot mechanisms, while Kitchen
can test common behaviour once. The project status and host inventory
boundary protects resource ownership when a host contains VMs from
multiple projects. The create and destroy proposal remains independently
reviewable while the optional operation contracts are refined.

See the [managed VM lifecycle design](../superpowers/specs/2026-11-30-managed-vm-lifecycle-design.md#follow-up-contracts)
for the proposed acceptance cases.
