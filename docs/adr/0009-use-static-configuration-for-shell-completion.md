# 9. Use static configuration for shell completion

Date: 2026-12-03

## Status

Proposed for Test Kitchen maintainer review

## Context

An installed shell completion runs as soon as a user presses Tab. The normal
`kitchen list --bare` path evaluates ERB, loads configured plugins, and opens
log files while building instances.

## Decision

Resolve and merge the same configuration files as the normal CLI, and share
its rules for suite and platform pairing, filters, and instance names.
Completion reads static YAML and stops before creating instances. If any
active configuration file contains ERB or cannot be read as static YAML,
return no instance suggestions.

## Consequences

Pressing Tab can offer instance names before project plugins are installed and
without running project Ruby or creating project files. ERB-driven projects
can still use `kitchen list` to discover names when the user explicitly runs
the command.
