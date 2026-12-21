---
title: kitchen init
menu:
  docs:
    identifier: cmd-init
    parent: commands
    weight: 75
---

Adds Test Kitchen support to an existing project. It writes a starter `kitchen.yml` in the project root and, optionally, adds `test-kitchen` to a `Gemfile`.

```bash
kitchen init [FLAGS]
```

### Examples

```bash
kitchen init                                    # defaults: kitchen-vagrant, shell provisioner
kitchen init -D kitchen-dokken -P dokken        # scaffold for the Dokken workflow
kitchen init -D kitchen-ec2                     # write driver.name: ec2
kitchen init --create-gemfile                   # create a Gemfile if none exists
```

### Flags

| Flag | Alias | Default | Description |
| ---- | ---- | ---- | ---- |
| `--driver GEM [GEM...]` | `-D` | `kitchen-vagrant` | Driver gem names. The first is used to generate `driver.name`. |
| `--provisioner NAME` | `-P` | `shell` | The default provisioner to write into `kitchen.yml`. |
| `--create-gemfile` | | `false` | Create a `Gemfile` if the project does not have one. |

`--driver` accepts a list. Only the first entry is used in the generated configuration. `--provisioner` takes a single name.

### What it creates

`kitchen init` writes a `kitchen.yml` in the project root, intended as a starting point rather than a finished configuration:

```yaml
---
driver:
  name: vagrant

provisioner:
  name: shell

platforms:
  - name: ubuntu-24.04
  - name: almalinux-10

suites:
  - name: default
    run_list:
    attributes:
```

The generator removes the `kitchen-` prefix from the first driver gem name. Check the plugin’s documented configuration name. For example, `-D kitchen-google` writes `name: google`, which must be changed to `name: gce` for [kitchen-google](/docs/drivers/google).

Declare the driver and other required plugins in your Gemfile or install them into the Ruby environment that runs `kitchen`. For the [Dokken workflow](/docs/drivers/dokken), install `kitchen-dokken` and set `transport.name: dokken` alongside the generated driver and provisioner settings.

If the project has a `metadata.rb`, the cookbook name is read from it and the default suite's run list is pre-populated with `recipe[<cookbook>::default]`.

Alongside `kitchen.yml`, init also:

| Action | Condition |
| ---- | ---- |
| Creates `test/integration/default/` | No test directory exists yet. |
| Creates `chefignore` | Always. |
| Adds `gem "test-kitchen"` to `Gemfile` | A `Gemfile` exists, or `--create-gemfile` was passed. |
| Appends `.kitchen/` entries to `.gitignore` | The project is a git repository. |
| Adds Kitchen Rake tasks to `Rakefile` | A `Rakefile` exists and does not already have them. |
| Adds Kitchen Thor tasks to `Thorfile` | A `Thorfile` exists and does not already have them. |

{{% info %}}
`--create-gemfile` defaults to `false`, so `kitchen init` will not create a `Gemfile` in a project that does not already have one. Pass the flag if you want dependency management via Bundler.
{{% /info %}}

### Automatic initialization

[`kitchen test`](/docs/commands/test) accepts `--auto-init`, which runs `kitchen init` when no configuration file is found:

```bash
kitchen test --auto-init
```

This is convenient for scripted setup, but for a real project it is better to run `kitchen init` deliberately and then edit the generated `kitchen.yml` to match your platforms and suites.

### After init

The generated file rarely survives contact with a real project unchanged. The usual next steps are to pick the [platforms](/docs/getting-started/12-adding-platform) you actually target, configure your [driver](/docs/drivers), and write a first test. The [Getting Started guide](/docs/getting-started/00-introduction) walks through this end to end.
