---
title: "kitchen converge"
slug: running-converge
menu:
  docs:
    parent: getting_started
    weight: 70
---

From the cookbook directory, run:

```bash
kitchen converge default-ubuntu-2404
```

The provisioner prepares the cookbook and its Policyfile, installs Cinc
Client in the guest if needed, and applies the Policyfile's default run
list. The `package 'git'` resource installs Git if it is missing. If Git
is already installed, the resource can report that it is up to date.

Run `kitchen list` to check that the instance's last action is
`Converged`. The guest stays running so you can inspect it or run converge
again after editing the recipe.

Test Kitchen returns exit status `0` after a successful converge. A failed
converge returns a non-zero status and reports the instance log path.

<div class="sidebar--footer">
<a class="button primary-cta" href="/docs/getting-started/manually-verifying">Next - Manually Verifying</a>
<a class="sidebar--footer--back" href="/docs/getting-started/writing-recipe">Back to previous step</a>
</div>
