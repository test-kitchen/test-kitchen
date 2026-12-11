---
title: "Creating a Cookbook"
slug: creating-cookbook
menu:
  docs:
    parent: getting_started
    weight: 30
---

Create a cookbook that installs [Git](https://git-scm.com/) in the guest:

```bash
cinc generate cookbook git_cookbook
cd git_cookbook
```

Cinc Workstation generates `recipes/default.rb`, `Policyfile.rb`,
`kitchen.yml` and a starter test at
`test/integration/default/default_test.rb`. It also initialises a Git
repository and commits the generated files.

Stay in the cookbook directory for the rest of the walkthrough.

<div class="sidebar--footer">
<a class="button primary-cta" href="/docs/getting-started/kitchen-yml">Next - The kitchen.yml</a>
<a class="sidebar--footer--back" href="/docs/getting-started/getting-help">Back to previous step</a>
</div>
