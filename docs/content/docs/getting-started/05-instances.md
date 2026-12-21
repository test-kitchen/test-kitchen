---
title: "Instances"
slug: instances
menu:
  docs:
    parent: getting_started
    weight: 50
---

An instance combines a suite and a platform from `kitchen.yml`. Test
Kitchen names this instance `default-ubuntu-2404` using the suite
`default` and the platform `ubuntu-24.04`.

Create the instance:

```bash
kitchen create default-ubuntu-2404
```

Vagrant starts the Ubuntu guest in VirtualBox. The first run may take
several minutes while Vagrant downloads the `bento/ubuntu-24.04` box.

Run `kitchen list` again. The instance's last action should now be
`Created`.

<div class="sidebar--footer">
<a class="button primary-cta" href="/docs/getting-started/writing-recipe">Next - Writing a Recipe</a>
<a class="sidebar--footer--back" href="/docs/getting-started/kitchen-yml">Back to previous step</a>
</div>
