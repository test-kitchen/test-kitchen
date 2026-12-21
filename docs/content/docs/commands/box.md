---
title: kitchen box
menu:
  docs:
    parent: commands
---

`kitchen box` can inspect a local or mounted manifest outside a Kitchen project.

```sh
kitchen box list --manifest /path/to/manifest.json
kitchen box doctor --manifest /path/to/manifest.json --provider parallels --architecture arm64 --checksum
```

Set `KITCHEN_BOX_MANIFEST` to use a default manifest. The manifest is a JSON
array with `name`, `version`, `provider`, `architecture`, `bytes` and
`sha256` for each archive. Set one source per entry:

- `file` is a `.box` filename in the manifest directory.
- `url` points to a downloadable archive over HTTPS. HTTP is allowed only
  for loopback hosts. Redirects from HTTPS must stay on HTTPS.
- A remote entry can add a nonempty `mirrors` array of URLs. Kitchen tries
  the primary `url` first, then the mirrors in order if a download fails
  or its archive does not match the pins. All sources must serve the same
  `bytes` and `sha256`. List and doctor omit query strings for all sources.

When a local entry has a `file` field, Kitchen ignores any accompanying `url`
metadata for compatibility with existing catalogs.

`bytes` pins the exact archive size and `sha256` pins its SHA-256 digest.
Doctor checks readability and size for local archives and skips remote
archives by default. With `--checksum`, doctor also checks local digests and
downloads selected remote archives to temporary storage to verify both pins.
Doctor leaves the driver cache untouched.

Drivers using the shared box library can set an exact `driver.box.version` or
a `driver.box.version_requirement` in the box map. A requirement such as
`">= 1.2, < 2"` selects the newest matching version for the driver's provider
and host architecture. To select a prerelease, include a prerelease version in
the requirement. A retry reuses its leased digest while a fresh instance can
select a newer matching archive. Keep the leased entry in the manifest for
retries.

Kitchen copies or downloads the selected archive to the local cache. The cache is keyed
by SHA-256, and the archive must match both pins before the driver can import
it. A repeat import reuses a verified cached copy without downloading again.
Cache location defaults to
`~/.cache/test-kitchen/boxes`. Set `KITCHEN_BOX_CACHE` or the supporting
driver's `box_cache` setting to override it.

Driver authors can include `Kitchen::Box::Source` from `kitchen/box/source`
and call `validate_catalog_box(provider)` from driver doctor for catalog
selectors. This checks the selection and cache destination, plus readability
and size for local catalog files. It creates no lease and skips remote I/O.
Drivers still handle their own validation for direct local paths.

Use `box outdated` to compare an exact current version with the newest
compatible version in the manifest. Use `box update` to verify and cache a
newer compatible archive for future instances. It does not change the
project's version pin, replace an existing guest, or create an instance lease.
Both commands require a box name, provider, and current version. They use the
host architecture unless you supply `--architecture`.

```sh
kitchen box outdated --name bento/ubuntu-24.04 --provider utm --version 1.2 --requirement '< 2'
kitchen box update --name bento/ubuntu-24.04 --provider utm --version 1.2 --requirement '< 2'
```

Drivers can publish a package with `Kitchen::Box::Package` from
`kitchen/box/package`. Pass the destination, provider and exported VM architecture
(for example, `arm64` or `amd64`), then call `publish(runner: method(:command))`.
In the block, export and validate the VM payload in the supplied staging
directory and return the top-level names to archive. Kitchen writes
`metadata.json`, publishes the archive without replacing an existing file, and
removes the staging directory.
A driver can pass a `before_publish:` callable to recheck the source VM after
archiving and before the archive becomes visible. Raise an exception or return
`false` to reject the archive. Returning `nil` accepts it. Kitchen removes the
staging directory in either case.

```sh
kitchen box prune --dry-run
kitchen box prune --dry-run --cache /path/to/local/cache --json
kitchen box prune --apply --provider utm
kitchen box remove SHA256
```

Prune requires exactly one of `--dry-run` or `--apply`. The preview reports
unused archives and their total size. Applying deletes matching cached
archives and preserves source archives. Use `box remove SHA256` for one exact
cached digest. Both operations keep archives with active leases, including
leases acquired after the scan. A filtered prune also keeps any archive whose
digest belongs to a catalogue identity outside the filters.
Drivers hold a cache lease from
before import until successful destroy, so the report excludes active
instances and failed creates that still need cleanup. Run `kitchen destroy`
before discarding the instance state so the driver can release its lease.

List, doctor and prune support `--json` and can filter by `--name`, `--version`,
`--provider` or `--architecture`. Prune reads only the cache and never needs
the source manifest.

Use `kitchen box cached` to list cached catalogue identities offline.
It supports the same identity filters as `box list` and includes each
archive's SHA-256. To produce a standalone `.box` from a cached digest:

```sh
kitchen box cached --provider utm --json
kitchen box repackage SHA256 /path/to/exported.box
```

Repackage verifies the copied archive's checksum, preserves the original
provider payload and metadata, and refuses to overwrite an existing
destination. Choose a destination outside the cache. On Unix-like systems,
the archive uses mode 0600. On Windows, use a destination directory with
permissions appropriate for the archive. Neither command contacts the catalogue.

## Download a box from a configured URL

Drivers that use the shared box loader can opt in to a remote archive using
`driver.box_url` or `driver.box_url_template`. For example, this project uses
the Vagrant Cloud archive layout with a native driver:

```yaml
driver:
  name: parallels
  box_server: https://vagrantcloud.com
  box_namespace: bento
  box_url_template: "%{server}/%{namespace}/boxes/%{platform}/versions/%{version}/providers/%{provider}/%{arch}/vagrant.box"

platforms:
  - name: ubuntu-24.04
    driver:
      box_version: "202510.26.0"
```

Kitchen expands the template with the platform name, driver provider and
host architecture. Give each platform a version when the template uses
`%{version}`. A platform can set an absolute `box_url` to override the template,
or set `box` to use a local path or manifest entry. Set `box_url_template: null`
on a platform that should use another kind of driver source. An explicit
`box_url` and `box` cannot be combined.

Use optional `box_sha256` and `box_bytes` to verify the archive against expected
content and size. With no checksum, Kitchen computes a digest after download
and retains that archive for retries of the same instance. A new instance can
download the URL again. Set a checksum to allow cache reuse across instances
without downloading first. URL templates do not change how Vagrant resolves
named boxes.


## Select a box from a Vagrant-compatible registry

Use `driver.box_registry` for a registry origin that serves Vagrant metadata
at `/api/v1/box/NAMESPACE/NAME`. Use a box map to select an exact version or
a compatible range:

```yaml
driver:
  name: utm
  box_registry: https://boxes.example.com
  box:
    name: bento/ubuntu-24.04
    version_requirement: ">= 202510.26, < 202600"
```

For a standalone Vagrant metadata document, set `box.metadata_url` instead
of the registry origin. The document must name the requested box and identify
the archive's provider, architecture and SHA-256. Kitchen selects the native
architecture, ignores withdrawn versions, and verifies the archive before
import. The byte count is checked when metadata supplies it.

Set `box.mirrors` to an ordered list of fallback archive URLs. Kitchen fetches
metadata first and tries the selected version's primary archive URL before
the configured mirrors. Every URL must serve the archive with the SHA-256
and byte count specified by the metadata. Use an exact version if the mirror
serves a specific version. For example:

```yaml
driver:
  name: utm
  box_registry: https://boxes.example.com
  box:
    name: bento/ubuntu-24.04
    version: "202510.26.0"
    mirrors:
      - https://mirror.example.com/ubuntu-24.04-202510.26.0-utm-arm64.box
```

The update commands also accept `--registry` or `--metadata-url` in place of
`--manifest`. Pass `--archive-mirrors URL ...` to `kitchen box update` to use
the same fallback when prefetching. For example:

```sh
kitchen box outdated --registry https://boxes.example.com --name bento/ubuntu-24.04 --provider utm --version 202510.26.0
kitchen box update --registry https://boxes.example.com --name bento/ubuntu-24.04 --provider utm --version 202510.26.0
```


After Kitchen verifies and leases a registry archive, a retry can use that
archive while the registry is offline. The retry checks the original selector,
cache location, lease and archive digest. If the archive is missing or corrupt,
Kitchen needs live metadata to retrieve the original digest. Destroy the
instance before changing its registry or version selector.

A lease saved before selector fingerprints were added needs one online retry.
Kitchen records the current selector only if it resolves to the saved digest.

## Trust a CA for box downloads

Set `driver.box_download_ca_file` to a PEM bundle or DER certificate when your
HTTPS box source uses a private certificate authority. Kitchen resolves relative
paths from the project root. The file adds to the default CA trust for registry
metadata and archive requests, including mirrors and HTTPS redirects.
Certificate and hostname verification still apply.

Use `--ca-file PATH` with `kitchen box doctor --checksum`,
`kitchen box outdated`, and `kitchen box update` for the same trust setting.

## Authenticate to a box registry

Set `driver.box_registry_token_env` to the name of an environment variable
that holds a bearer token. This works with `box_registry` and explicit
`box.metadata_url` selections over HTTPS. Kitchen sends the token to the
metadata URL's origin, including archive requests and redirects to that same
origin. Archive hosts on a different origin receive no bearer token.
A retry using an existing verified cache lease works without the token.

Use `--registry-token-env NAME` with `kitchen box outdated` or
`kitchen box update` to use the same authentication.
