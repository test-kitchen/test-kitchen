---
title: kitchen snapshot
menu:
  docs:
    identifier: cmd-snapshot
    parent: commands
    weight: 70
---

Exports a single existing instance as an artifact, as implemented by that instance's [driver](/docs/drivers). The driver determines the artifact format, such as a Vagrant box, Docker image, or cloud image.

```bash
kitchen snapshot export INSTANCE|REGEXP
```

### Flags

| Flag | Alias | Description |
| ---- | ---- | ---- |
| `--log-level LEVEL` | `-l` | `debug`, `info`, `warn`, `error`, or `fatal`. |
| `--log-overwrite` | | Set to `false` to keep old log files. |
| `--color` | | Toggle color output. |

### One instance at a time

Like [`kitchen login`](/docs/commands/login), `snapshot export` operates on exactly one instance. A target matching several instances is an error.

### Driver support

`kitchen snapshot export` depends on the driver implementing an export.

| Driver | Produces |
| ---- | ---- |
| [kitchen-vagrant](/docs/drivers/vagrant) | A `.box` file from the converged VM. |
| [kitchen-docker](https://github.com/test-kitchen/kitchen-docker) | A Docker image committed from the container. |

Check the driver's own documentation for what it emits, where it writes it, and which configuration options control naming.

### Export an existing instance

Export can save the work of a long converge for local reuse.

```bash
kitchen converge base-ubuntu-2204   # do the expensive setup
kitchen snapshot export base-ubuntu-2204    # capture the result
```

The resulting artifact can then be used as the starting image for other instances, so subsequent runs begin from a machine that already has the dependencies installed.

{{% warning %}}
Anything present on the instance ends up in the artifact — including credentials your provisioner uploaded, SSH keys, shell history, and log files. Treat an exported artifact as sensitive unless you have deliberately cleaned it, and never publish one built from a converge that used real secrets.
{{% /warning %}}
