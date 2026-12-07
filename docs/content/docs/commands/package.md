---
title: kitchen package
menu:
  docs:
    identifier: cmd-package
    parent: commands
    weight: 70
---

Asks each matching instance’s [driver](/docs/drivers) to package it. The driver determines the artifact format and where it is written.

```bash
kitchen package [INSTANCE|REGEXP|all]
```

### Flags

| Flag | Alias | Description |
| ---- | ---- | ---- |
| `--log-level LEVEL` | `-l` | `debug`, `info`, `warn`, `error`, or `fatal`. |
| `--log-overwrite` | | Set to `false` to keep old log files. |
| `--color` | | Toggle color output. |

### Choose the instances

Test Kitchen 4 attempts to package every matching instance in sequence. With `all` or no selector, it attempts to package every configured instance. Pass an instance name to target a single instance.

### Driver support

Packaging is optional for drivers. A driver can inherit the default hook, which does nothing and can leave `kitchen package` with a successful exit status and no artifact. In automation, check that the expected artifact was produced.

| Driver | Produces |
| ---- | ---- |
| [kitchen-vagrant](/docs/drivers/vagrant) | A `.box` file from the converged VM. |
| [kitchen-docker](https://github.com/test-kitchen/kitchen-docker) | A Docker image committed from the container. |

Check the driver's own documentation for what it emits, where it writes it, and which configuration options control naming.

### Typical use

The point of packaging is to skip work later. A converge that installs a large set of dependencies can be run once and captured:

```bash
kitchen converge base-ubuntu-2204   # do the expensive setup
kitchen package base-ubuntu-2204    # capture the result
```

The resulting artifact can then be used as the starting image for other instances, so subsequent runs begin from a machine that already has the dependencies installed.

{{% warning %}}
Anything present on the instance ends up in the artifact — including credentials your provisioner uploaded, SSH keys, shell history, and log files. Treat a packaged image as sensitive unless you have deliberately cleaned it, and never publish one built from a converge that used real secrets.
{{% /warning %}}
