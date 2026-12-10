---
title: kitchen publish
menu:
  docs:
    identifier: cmd-publish
    parent: commands
    weight: 37
---

Publishes an artifact from an existing instance after Kitchen records a successful
verification. The driver must implement the [publish hook](/docs/reference/current-driver-contract/#publishing).
It decides what artifact to produce, how to prepare the image, and where to make
the result available. Check its documentation for any separate sharing steps.

```bash
kitchen test default-ubuntu-2404 --destroy=never
kitchen publish default-ubuntu-2404
kitchen destroy default-ubuntu-2404
```

Run the destroy step after publication succeeds. The publish command only invokes the
driver's artifact operation and leaves the source running, including after a failed
publication attempt. Cloud instances can incur charges until you destroy them.

Use [`kitchen build`](/docs/commands/build) to start from a clean instance and clean up
automatically after a successful publication.

## Check the published artifact

Keep the artifact ID from the driver and complete any driver-specific sharing
steps. If the driver supports release reporting, use
[`kitchen release-status`](/docs/commands/release-status) to check sharing and
review any scan findings for that artifact:

```bash
kitchen release-status default-ubuntu-2404 --artifact-id=ami-0123456789abcdef0
```

You can run this check after destroying the source instance. Run it again later
to see updated scan results.
