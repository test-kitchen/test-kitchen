---
title: kitchen build
menu:
  docs:
    identifier: cmd-build
    parent: commands
    weight: 36
---

Builds an artifact from a clean, verified instance using a driver that supports publishing.

```bash
kitchen build default-ubuntu-2404
```

For each matching instance, Kitchen destroys any existing instance, creates a fresh one,
converges it, sets up the verifier, verifies it, publishes the artifact, and destroys the
source instance after publication succeeds. Pass an instance name, a regular expression,
or `all`. Kitchen processes matching instances one at a time.

A failed verification prevents publication. This includes failures in the
`pre_verify`, `post_verify` and `finally_verify` hooks. Starting another lifecycle action
invalidates the previous pass before hooks run. After an interruption, verify
the source again before publishing. If the driver refuses teardown while an
upload or capture is pending, retry publication with the original verification
only when no cleanup hook ran and the driver left the source unchanged.

If verification or publication fails, Kitchen leaves the source instance available
for troubleshooting. After fixing the failure, verify
the instance if needed and retry with [`kitchen publish`](/docs/commands/publish). Use
[`kitchen destroy`](/docs/commands/destroy) when you are done with the source.

Run one Kitchen command at a time against a given instance. Kitchen rejects
overlapping lifecycle, snapshot export and publication commands for the same
instance. If the artifact was published but teardown failed, use `kitchen destroy`
to retry cleanup.

After the build, follow the driver's sharing steps and
[check the published artifact](/docs/commands/publish/#check-the-published-artifact).
