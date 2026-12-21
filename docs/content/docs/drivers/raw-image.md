---
title: Raw Image
menu:
  docs:
    parent: drivers
    weight: 15
---

Use `kitchen-raw-image` to customise a local Linux disk image and package a copy for flashing or deployment. Kitchen provisions a private copy of the image in a chroot and preserves the source file. [Driver source and options](https://github.com/test-kitchen/kitchen-raw-image)

## Set up the plugin and helper

Add these dependencies to your project's Gemfile to use the driver from source. Test Kitchen 4.3 provides the `package` command used by the driver.

```ruby
source "https://rubygems.org"

gem "test-kitchen", github: "test-kitchen/test-kitchen", tag: "v4.3.0"
gem "kitchen-raw-image", github: "test-kitchen/kitchen-raw-image",
  ref: "bc637584668e0e54a7f828f7f915d034d2d0fc80"
```

Run `bundle install`. Use a local Linux Docker engine or Docker Desktop with Linux loop device support. Build the helper from a checkout of the driver at the same revision. This example targets an x86-64 guest.

```bash
docker build --platform linux/amd64 -t kitchen-raw-image:local helper
docker image inspect kitchen-raw-image:local --format '{{.Id}}'
```

Use a trusted source image and provisioning inputs. The helper mounts the guest filesystems and executes commands inside them.

## Configure the image

In `kitchen.yml`, use the local helper's full image ID and the SHA-256 of the source file as supplied, including compression. Set `root_partition` to the partition containing the root filesystem.

```yaml
driver:
  name: raw_image
  source: base.img.xz
  source_sha256: "<SHA-256 of base.img.xz>"
  root_partition: 1
  helper_image: "sha256:<local helper image ID>"
  helper_platform: linux/amd64
  export: candidate.img.xz

transport:
  name: raw_image

provisioner:
  name: raw_image
  command: 'printf "%s\n" example > /etc/hostname'

platforms:
  - name: linux-disk

suites:
  - name: image
```

The driver supports 512-byte-sector MBR and GPT images with ext2, ext3, or ext4 roots. Use `root_partition: disk` for a raw filesystem without a partition table. Use `mounts` for additional ext or FAT partitions that provisioning needs to access.

For an Ubuntu Raspberry Pi image with firmware on partition 1 and root on partition 2, set the following in the driver configuration. For Armbian and other board images, check the partition numbers and guest mount paths for the exact image you are using.

```yaml
root_partition: 2
mounts:
  /boot/firmware: 1
```

## Choose a guest architecture

Use `linux/amd64` for x86-64 or `linux/arm64` for ARM64, including 64-bit Raspberry Pi images. Use the same platform for `docker build --platform` and `driver.helper_platform`. Both helpers support shell commands and Cinc cookbook provisioning.

For other architectures with a compatible Linux container base image, build the `shell-helper` target and use `provisioner.command`. For example, build with `--platform linux/arm/v7 --target shell-helper` for an ARMv7 guest.

When the guest architecture differs from the Docker host, the engine needs QEMU user-mode emulation registered with `binfmt_misc` and the `F` flag so the guest executables can run inside the chroot. [Docker multi-platform setup](https://docs.docker.com/build/building/multi-platform/#qemu)

## Provision and package

Run these commands from the project directory. The example configuration creates an instance named `image-linux-disk`.

```bash
bundle exec kitchen create image-linux-disk
bundle exec kitchen converge image-linux-disk
bundle exec kitchen package image-linux-disk
bundle exec kitchen destroy image-linux-disk
```

`kitchen package` requires a successful converge and writes the configured export. Choose `.img` or `.raw` for a raw image, `.img.xz` or `.raw.xz` for XZ compression, or `.tar` for an archive containing `disk.img`. `kitchen destroy` removes the working copy and staging files. Verify the packaged image's boot behaviour on the target device or with a compatible full-system emulator.
