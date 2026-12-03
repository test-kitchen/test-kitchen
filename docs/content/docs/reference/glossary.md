---
title: Glossary
menu:
  docs:
    parent: reference
    weight: 25
---

Berksfile
: the file `berks` loads to determine sources and dependencies

Berkshelf
: a tool to resolve cookbook dependencies

driver
: a Test Kitchen plugin that manages the resources an instance runs on

hypervisor
: a piece of software that allows one to create and run virtual machines

instance lifecycle
: the sequence of Test Kitchen actions that take an instance from creation through testing and destruction

instance checkpoint
: saved progress that lets Test Kitchen resume an unfinished action for an instance

managed VM
: a virtual machine created for a Test Kitchen instance and owned by its driver for teardown

project status
: the saved lifecycle state and available backend state of the instances configured for the current project

provider inventory
: the resources reported by a selected provider, which may include resources outside the current project

recovery locator
: information a driver can use to find the VM from an unfinished create action

regular expression
: a "sequence of characters that define a search pattern", in the context of Test Kitchen we allow a user to specify instances with regular expressions like `^default-ubuntu`

Vagrant
: a piece of software that abstracts away hypervisor details to provide a consistent experience and interface to virtual machines

virtual machine
: a machine that is virtualized, i.e. running on a hypervisor

VirtualBox
: a freely available hypervisor from Oracle

VMware Fusion
: a for-pay hypervisor from VMware exclusively for macOS

VMware Workstation
: a for-pay hypervisor from VMware for Linux and Windows
