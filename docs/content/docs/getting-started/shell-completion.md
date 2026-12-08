---
title: Shell completion
menu:
  docs:
    parent: getting_started
    weight: 185
---

Install the completion script for your shell, then try `kitchen verify def`
and press Tab. Kitchen offers configured instance names beginning with `def`.
Completion works for direct `kitchen` commands.

## Bash 5

```bash
mkdir -p ~/.config/test-kitchen
kitchen completion bash > ~/.config/test-kitchen/completion.bash
```

Add `source ~/.config/test-kitchen/completion.bash` to your interactive Bash
startup file after any other Kitchen completion registration. Start a new Bash
session to load it.

## Zsh

```zsh
mkdir -p ~/.zfunc
kitchen completion zsh > ~/.zfunc/_kitchen
```

Add `fpath=(~/.zfunc $fpath)` to `~/.zshrc` before `compinit` runs, then
start a new Zsh session. If you already enable a Kitchen completion plugin,
disable that plugin so Zsh uses this definition.

## Fish

```fish
set -l fish_config_dir ~/.config
if set -q XDG_CONFIG_HOME[1]
    set fish_config_dir "$XDG_CONFIG_HOME"
end
mkdir -p "$fish_config_dir/fish/completions"
kitchen completion fish > "$fish_config_dir/fish/completions/kitchen.fish"
```

Start a new Fish session so it discovers this file ahead of its bundled
Kitchen completion.

## Which instances appear?

Completion uses the working directory and the same configuration paths and
overrides as Kitchen. It reads static YAML without evaluating ERB or loading
plugins. If a configuration file contains ERB, the configuration is malformed,
or there is no project, the instance position offers no suggestions. Run
`kitchen list` in a trusted project to inspect instances defined with ERB.

You can still enter a regular expression or `all` where the command accepts
one. `kitchen test` offers suggestions for subsequent target arguments too.
When you enter multiple targets, Kitchen combines them as a regular expression.
