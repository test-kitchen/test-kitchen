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

For drivers that publish to Cinc Boxes, reserve the exact box version for one
publisher and variant. Cinc Boxes activates the whole version together. Use a
separate version or box name for another Kitchen publisher and avoid editing the
draft concurrently.

```bash
kitchen test default-ubuntu-2404 --destroy=never
kitchen publish default-ubuntu-2404
kitchen destroy default-ubuntu-2404
```

Older Kitchen versions could record a pass before verification hooks finished.
If you are upgrading with an existing instance, run `kitchen verify` again before
publishing. Kitchen cannot identify a failed hook from the older state alone.

Run the destroy step after publication succeeds. The publish command only invokes the
driver's artifact operation and leaves the source running, including after a failed
publication attempt. Cloud instances can incur charges until you destroy them.

Use [`kitchen build`](/docs/commands/build) to start from a clean instance and clean up
automatically after a successful publication.

## Check the published artifact

After `kitchen publish` or [`kitchen build`](/docs/commands/build), keep the
artifact ID from the driver and complete any driver-specific sharing steps.
If the driver supports release reporting, use `kitchen publish status` to check
sharing and review existing scan findings:

```bash
kitchen publish status default-ubuntu-2404 --artifact-id=ami-0123456789abcdef0
```

The instance selector chooses the driver and its credentials. Supply the
artifact ID from the current or an earlier release. This is a read-only check
you can run after destroying the source instance. It preserves existing instance
logs and sends diagnostics to stderr so that JSON output can be piped to other tools.

In `kitchen tui`, open **Actions** for an instance whose driver supports release
reporting and press **r** to enter the same artifact ID.

The CLI and TUI group findings by package and show the upgrade when the scanner
reports a fix. Add `--json` to get the individual findings with their severity,
numeric score, score source, and timestamps where the scanner provides them.

In the TUI release report, use the filters to narrow the findings before Kitchen
groups them by package:

- **s** switches between all severities and High/Critical.
- **m** sets an inclusive minimum score from 0 to 10. Findings with no score
  are omitted while a minimum is set.
- **d** includes findings first observed on or after the entered UTC date
  (`YYYY-MM-DD`). Findings with no first-observed timestamp are omitted
  while a date is set.
- **x** resets all filters. You can clear the score or date individually by
  submitting its prompt with an empty value.
