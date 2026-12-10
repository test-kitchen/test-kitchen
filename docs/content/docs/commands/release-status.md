---
title: kitchen release-status
menu:
  docs:
    identifier: cmd-release-status
    parent: commands
    weight: 38
---

Read the release report for an artifact after
[`kitchen publish`](/docs/commands/publish) or
[`kitchen build`](/docs/commands/build). Point the command at one Kitchen
instance to select the driver and its credentials. Supply the artifact ID from
the current or an earlier release.

```sh
kitchen release-status default-ubuntu-2404 --artifact-id=ami-0123456789abcdef0
```

For an EC2 AMI, run the command after your sharing step to confirm its
launch permissions and review existing scan findings. This is a read-only
command. In `kitchen tui`, open **Actions** for an instance whose driver
supports release status and press **r** to enter the same artifact ID.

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
