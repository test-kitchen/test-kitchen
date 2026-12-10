---
title: kitchen release-status
menu:
  docs:
    identifier: cmd-release-status
    parent: commands
    weight: 38
---

Read the release report for an artifact using its driver. Point the command
at one Kitchen instance to select the driver and its credentials. The artifact
ID may refer to an earlier release.

```sh
kitchen release-status default-ubuntu-2404 --artifact-id=ami-0123456789abcdef0
```

For an EC2 AMI, run the command after your sharing step to confirm its
launch permissions and review existing scan findings. This is a read-only
command. In `kitchen tui`, open **Actions** for an instance whose driver
supports release status and press **r** to enter the same artifact ID.
