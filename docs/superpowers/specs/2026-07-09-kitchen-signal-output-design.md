# Actionable Kitchen failures

The failure brief uses Kitchen's structured logs to show the original failing
phase and provide a diagnostic for the current instance. Its share preview uses
controlled summaries because transport output and provider errors can include
connection details.

## First release

Kitchen classifies failures at the managed VM and SSH connection boundaries.
It records the classification alongside the existing failure message with the
instance, action and invocation IDs. Lifecycle commands render the diagnostic
when requested with `--failure-guidance`. Existing CLI invocations keep their
output and exit codes.

The diagnostic names one current instance exactly. Doctor runs read-only live
checks where supported and reports skipped and failed checks. Interactive
doctor uses those checks by default. Exact doctor runs them in any environment,
including CI. The copy action sends the diagnostic, invocation ID or previewed
brief separately. Raw error strings and provider identifiers stay in the logs.

## Verification

- An ambiguous lookup or interrupted teardown offers diagnosis only.
- A copied command fails if the instance name disappears, even if a similar
  name exists. A replaced saved state invalidates an in-flight diagnosis.
- SSH authentication failures can advise a connectivity check. Errors from a
  remote command or transfer keep their existing handling.
- The share preview matches the clipboard payload and omits raw errors. Older
  logs without a Kitchen invocation ID never supply a session ID as a run ID.
- Legacy stderr, exit statuses and CLI log rendering retain their contracts.

An independent design review challenged ambiguous provider outcomes,
changed targets, SSH error classification and copy handling. It called for
exact selection, controlled summaries and identity checks across saved events.
A later release can offer explicit recovery commands after it can verify the
original recovery record and provider evidence before acting.
