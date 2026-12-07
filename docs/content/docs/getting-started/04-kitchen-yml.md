---
title: "kitchen.yml"
slug: kitchen-yml
menu:
  docs:
    parent: getting_started
    weight: 40
---

Cinc Workstation generated `kitchen.yml` when you created the cookbook.
Replace its contents with the configuration below to run a single suite on
Ubuntu 24.04. The `cinc_infra` provisioner installs Cinc Client 19 in the
guest and applies the run list in `Policyfile.rb`.

```yaml
---
driver:
  name: vagrant
  provider: virtualbox

provisioner:
  name: cinc_infra
  product_version: "19"

verifier:
  name: inspec

platforms:
  - name: ubuntu-24.04

suites:
  - name: default
    verifier:
      inspec_tests:
        - test/integration/default
```

Run `kitchen list`. It should show one instance named
`default-ubuntu-2404` with the last action shown as `<Not Created>`.

<div class="sidebar--footer">
<a class="button primary-cta" href="/docs/getting-started/instances">Next - Instances</a>
<a class="sidebar--footer--back" href="/docs/getting-started/creating-cookbook">Back to previous step</a>
</div>
