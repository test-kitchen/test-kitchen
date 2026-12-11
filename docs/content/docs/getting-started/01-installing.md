---
title: "Installing"
slug: installing
menu:
  docs:
    parent: getting_started
    weight: 10
---

This walkthrough uses Cinc Workstation, Vagrant and VirtualBox. The cookbook
runs in an Ubuntu 24.04 guest.

### Cinc Workstation

[Install Cinc Workstation](https://cinc.sh/docs/workstation/#install) for your
host. It bundles the `cinc` cookbook generator, Test Kitchen, the
`kitchen-vagrant` driver, the `kitchen-cinc` provisioner and the
`kitchen-inspec` verifier with Cinc Auditor.

Check that the Workstation commands are on your path:

```bash
cinc --version
kitchen version
git --version
```

The cookbook generator uses Git to make an initial commit. Make sure Git has
your name and email configured. If you sign commits, make sure your signing
tool is available.

For a standalone Test Kitchen installation, see the
[project installation instructions](https://github.com/test-kitchen/test-kitchen#quick-start).
The cookbook commands below assume Cinc Workstation.

### Vagrant and VirtualBox

Install [Vagrant](https://developer.hashicorp.com/vagrant/install) and
[VirtualBox](https://www.virtualbox.org/wiki/Downloads) for your host. Your
host must support hardware virtualisation. On x86 hosts, you may need to
enable it in the firmware. On Windows, check the
[VirtualBox documentation](https://www.virtualbox.org/manual/) for guidance
on running with Hyper-V.

The Ubuntu box needs a VirtualBox build for your host architecture. Use an
AMD64 build on an x86-64 host and an ARM64 build on an ARM64 host, including
Apple silicon.

Check that both commands are available:

```bash
vagrant --version
VBoxManage --version
```

<div class="sidebar--footer">
<a class="button primary-cta" href="/docs/getting-started/getting-help">Next - Getting Help</a>
<a class="sidebar--footer--back" href="/docs/getting-started/">Back to previous step</a>
</div>
