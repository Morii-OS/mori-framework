# Mori Framework

The shared system libraries of the Mori desktop, on the [cutefish-toolkit](https://github.com/cutefishos/cutefish-toolkit) base library: clients of the system services, the file library, and the PDF reader built on PDFium. Every Mori application links against at least one of the three.

- `clients/`: clients of system services (accounts, appearance, audio,
  BlueZ, display, NetworkManager, power profiles, time and date, UPower), one
  library each, in the `CutefishClients` package.
- `files/`: file listing, MIME types, operations, trash, volumes and
  thumbnails, in the `CutefishFiles` package.
- `pdf/`: PDF documents (pages, rendering, text, search, links, outline)
  read with [PDFium](https://pdfium.googlesource.com/pdfium/), in the
  `CutefishPdf` package.

## Dependencies

### Debian/Ubuntu

```shell
sudo apt install cmake pkg-config build-essential git curl \
    libicu-dev libpng-dev \
    libpipewire-0.3-dev libspa-0.2-dev libgtest-dev \
    libfreetype-dev libharfbuzz-dev liblcms2-dev libopenjp2-7-dev libjpeg-dev zlib1g-dev \
    libhwy-dev libabsl-dev
```

### Arch Linux

```shell
sudo pacman -S --needed base-devel cmake pkgconf git curl \
    icu libpng pipewire gtest \
    freetype2 harfbuzz lcms2 openjpeg2 libjpeg-turbo zlib highway abseil-cpp
```

and [cutefish-toolkit](https://github.com/cutefishos/cutefish-toolkit).

## Build and Install

PDFium is fetched at a pinned revision and built into `cutefish-pdf`:

```shell
scripts/fetch-pdfium.sh
mkdir build
cd build
cmake ..
make
sudo make install
```

## License

BSD-3-Clause; see [LICENSE](LICENSE). PDFium, built into `cutefish-pdf`, is
under its own BSD-style licence, in `third_party/pdfium/LICENSE` once
fetched; its bundled AGG 2.3 under the notices in its sources.

## Part of Mori OS

Mori OS is a personal Linux distribution for people at home on a Mac. Its desktop
is derived from the [Cutefish](https://github.com/cutefishos) desktop, and this
repository is Mori's copy of
[`cutefishos/cutefish-framework`](https://github.com/cutefishos/cutefish-framework).

**Naming.** The CMake packages (`CutefishClients`, `CutefishFiles`, `CutefishPdf`) and the `cutefish_*` headers stay as they are: they are what `find_package` and every consumer in the desktop look for, and the Debian package names that other software depends on are built from them.

**Provenance.** No commit was rewritten and no licence header was changed during
the migration, so `git log` and `git blame` in this repository still name the
original authors. The licence terms of each component and the record of what Mori
is built on live in
[`mori-os`](https://github.com/Morii-OS/mori-os) — see
[docs/architecture.md](https://github.com/Morii-OS/mori-os/blob/main/docs/architecture.md)
for how the pieces fit.

**Build.** This repository is compiled and tested by Mori's own continuous
integration, the reusable workflows in
[`Morii-OS/.github`](https://github.com/Morii-OS/.github), against Mori sources on
every push and pull request.

**Status.** Mori CI builds it and runs its 198 tests on every push and pull request. Mori publishes no download yet - no APT repository, no signing key of its own, no ISO to install from - so the way to use it is to build it from source.

**Contributing.** [How to send a change](https://github.com/Morii-OS/.github/blob/main/CONTRIBUTING.md) - [build guide](https://github.com/Morii-OS/mori-os/blob/main/docs/building.md) - [where to ask](https://github.com/Morii-OS/.github/blob/main/SUPPORT.md)
