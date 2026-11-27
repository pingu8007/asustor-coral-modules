# asustor-coral-modules

Builds the Coral Edge TPU PCIe/M.2 kernel modules (`gasket.ko`, `apex.ko`) for
ASUSTOR NAS models running ADM on the vendor x86-64 `5.13.x` kernel.

ADM does not ship these modules and has no DKMS, so they have to be
cross-compiled against ASUSTOR's published kernel source and loaded with
`insmod`.

**Status: working on one tested NAS** (AS6704T, ADM 4.3.3.RY62 and
4.3.4.RBO1, Frigate in Docker). See [Verification](#verification).

> **AI-generated content.** This repository is written and maintained by
> Claude, an AI model made by Anthropic, acting on behalf of the repository
> owner. That covers the workflow, scripts, documentation and commit
> messages. Treat it accordingly: review before use, and verify on your own
> hardware. See [AI disclosure](#ai-disclosure).

## Target

| Item | Value |
|---|---|
| ADM build | 4.3.4.RBO1 (also tested on 4.3.3.RY62) |
| Kernel release | `5.13.x` (literal string; source is 5.13.19) |
| vermagic | `5.13.x SMP mod_unload modversions` |
| Architecture | x86-64 |
| Compiler | `x86_64-asustor_x64_g3_2020.12.24-linux-gnu-gcc` 7.4.0 |

## How the build works

The [workflow][wf] runs on GitHub Actions:

1. Downloads ASUSTOR's cross toolchain and kernel GPL source tarball.
2. Applies the kernel config exported from the NAS (`config/`), then reports
   any option that `olddefconfig` had to change ("config drift").
3. Builds the full kernel tree. `CONFIG_MODVERSIONS=y` requires
   `Module.symvers`, which only exists after a full build.
4. Builds [gasket-driver][gasket] out of tree against that kernel.
5. Checks architecture and vermagic, then uploads a tarball with the modules,
   `load.sh`, `BUILD_INFO` and the symbol CRC list.
6. On `main`, publishes that tarball as a GitHub release.

A push that touches the workflow, `config/`, `scripts/` or `.ci/` triggers a build with
the defaults. "Run workflow" lets you override every input.

[wf]: .github/workflows/build-coral-modules.yml
[gasket]: https://github.com/google/gasket-driver

## Sources

| Resource | Location |
|---|---|
| Kernel GPL source | [SourceForge `asgpl`, ADM4.3.3 x86-64][gpl] |
| Cross toolchain | [ASUSTOR Developer Corner][tools] |
| Driver | [google/gasket-driver][gasket] (archived upstream) |

[gpl]: https://sourceforge.net/projects/asgpl/files/ADM4.3.3/ADM4.3.3_x86_64_kernel_5.13.x/
[tools]: https://developer.asustor.com/tools

## Installing on the NAS

1. Download the tarball from the [latest release][rel] and extract it on the
   NAS.
2. As root, run `./load.sh`.
3. Verify:

   ```sh
   lsmod | grep -E '^(gasket|apex) '
   ls -l /dev/apex_*
   ```

The modules are not persistent. To load them at boot:

1. Copy `gasket.ko` and `apex.ko` to a directory on a data volume, so they
   survive ADM updates.
2. Install [`coral-tpu-init.sh`](scripts/coral-tpu-init.sh) as an ADM startup
   script and point `MODULE_DIR` at that directory.

After an ADM update the kernel may change. If the modules then fail to load
at boot, rebuild them for the new ADM build; the failure itself is harmless.

`/dev/apex_0` is created as `root:root` with mode `0660`. A container that
runs as root can use it when the device is passed through (for example
`--device /dev/apex_0`). A non-root container needs the device's group or
mode changed first.

If `insmod` fails, the reason is in `dmesg | tail -n 20`. BusyBox `insmod`
itself only prints a generic error.

[rel]: https://github.com/pingu8007/asustor-coral-modules/releases/latest

## Verification

Tested by the repository owner on an AS6704T running ADM 4.3.3.RY62 with a
Coral M.2 Accelerator, using the artifact built from commit `e4e9182`:

| Check | Result |
|---|---|
| `insmod gasket.ko`, `insmod apex.ko` | Loaded, no symbol CRC errors |
| `/dev/apex_0` | Present |
| `/sys/class/apex/apex_0/status` | `ALIVE` |
| `/sys/class/apex/apex_0/temp` | Plausible reading (about 37.5 °C) |
| `/proc/interrupts` | 13 MSI-X vectors assigned to `apex` |
| PCIe link | 5.0 GT/s, width 1 |
| Load at boot from a startup script | Loaded, no errors in `dmesg` |
| Frigate (Docker) | Starts its Edge TPU detector |

After the owner updated the same NAS to ADM 4.3.4.RBO1 (kernel rebuilt
2026-11-23 with a TCP security patch), the same modules still loaded at boot
without symbol CRC errors and `/dev/apex_0` was present. The kernel config of
RBO1 is identical to RY62.

Not tested: long-term stability, other NAS models, other ADM builds, and
non-root containers. Releases built after `e4e9182` use the same sources and
config but have not been loaded on hardware individually.

You can repeat these checks with BusyBox tools only:

```sh
cat /sys/class/apex/apex_0/status
cat /sys/class/apex/apex_0/temp
grep -i apex /proc/interrupts
dmesg | grep -i -E 'apex|gasket'
```

## Known risk

The NAS kernel checks the CRC of every symbol a module imports. The published
kernel source (dated 2026-06-11) is older than the kernel shipped in
4.3.3.RY62 (built 2026-08-11), and ADM received kernel security patches in
between. If any of those patches changed a symbol that `gasket` or `apex`
imports, `insmod` fails with `disagrees about version of symbol <name>`.

On the tested builds above the CRCs matched, including after the RBO1
kernel patch. That result holds only for those ADM builds: a later ADM update
can change the kernel and break it.

A CRC mismatch is rejected before any module code runs, so trying to load the
modules is safe. `modversions.txt` in the artifact lists the CRCs the modules
expect.

## Adding another ADM build

1. On the NAS: `zcat /proc/config.gz > adm-<build>.config`
2. Commit the file to `config/`.
3. Run the workflow with `adm_build` set to `<build>` and, if ASUSTOR has
   published a newer tarball, the matching `kernel_tarball` and SHA-1.

The kernel config contains build options only. Do not commit anything else
from the NAS (hostnames, serial numbers, network settings).

## AI disclosure

- **Authored by AI**: every file in this repository except the kernel config
  under `config/` was generated by Claude (Anthropic). The config is an
  unmodified export from a NAS, supplied by the repository owner.
- **Maintained by AI**: commits, CI fixes and releases are made by Claude.
  Commits carry a `Co-Authored-By: Claude` trailer.
- **Human involvement**: the owner supplies hardware facts and test results
  from a real NAS, and sets the project rules. The owner does not review each
  change line by line.
- **Third-party code is not AI-generated**: the Linux kernel, ASUSTOR's
  toolchain and gasket-driver are downloaded at build time and are not part
  of this repository.
- **Verification state**: what has and has not been tested on real hardware
  is stated under [Verification](#verification). Hardware tests are run by
  the owner, not by the AI. Nothing is claimed to work beyond that.

## Project rules

- No paid resources. CI uses only standard GitHub-hosted runners, which are
  free for public repositories. No larger runners, paid services or paid
  storage without the owner's explicit permission.
- No private information: only build options and hardware model names.

## License

The build scripts in this repository are provided as-is. The kernel and
gasket-driver are GPL-2.0; binaries built by the workflow are derived from
them and are distributed under the same terms.
