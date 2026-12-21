---
title: kitchen exec
menu:
  docs:
    identifier: cmd-exec
    parent: commands
    weight: 65
---

Runs a single command on one or more instances through their configured transport and reports the output. Where [`kitchen login`](/docs/commands/login) gives you an interactive session on one machine, `kitchen exec` runs one non-interactive command across many.

```bash
kitchen exec [INSTANCE|REGEXP|all] -c REMOTE_COMMAND
```

### Examples

```bash
kitchen exec default-ubuntu-2204 -c "uptime"
kitchen exec all -c "cat /etc/os-release"
kitchen exec ubuntu -c "systemctl is-active nginx"
kitchen exec all -c "df -h /"
```

### Flags

| Flag | Alias | Description |
| ---- | ---- | ---- |
| `--command COMMAND` | `-c` | The command to run on the instance. Required. |
| `--log-level LEVEL` | `-l` | `debug`, `info`, `warn`, `error`, or `fatal`. |
| `--log-overwrite` | | Set to `false` to keep old log files. |
| `--color` | | Toggle color output. |

### Quoting

Quote the command as one argument. For an SSH target, the local shell can expand variables before Kitchen sends the command:

```bash
kitchen exec all -c "echo $HOME"    # expands locally, before sending
kitchen exec all -c 'echo $HOME'    # expands on the instance
```

Single quotes are usually what you want when the command references remote environment variables.

### Running across a matrix

Use an instance name, a regular expression or `all` to select targets:

```bash
# what kernel is each platform running?
kitchen exec all -c "uname -r"

# is the service up everywhere?
kitchen exec all -c "systemctl is-active nginx"

# confirm a package version across the matrix
kitchen exec all -c "nginx -v"
```

This is often faster than logging into each instance in turn, and the output is labelled per instance.

### When to use it instead of a test

`kitchen exec` can fail the invocation when the configured transport reports a nonzero command exit status. Use the [verifier](/docs/verifiers) for repeatable assertions about the command output or instance state:

```ruby
# test/integration/default/nginx_test.rb
describe service('nginx') do
  it { should be_running }
end
```

{{% info %}}
Use command syntax appropriate to the configured transport and shell. For example, on a Windows target configured to use WinRM with PowerShell:

```bash
kitchen exec windows -c "Get-Service W3SVC"
```

{{% /info %}}
