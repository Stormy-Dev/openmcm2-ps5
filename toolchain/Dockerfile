# OpenMCM2-PS5 Build-Host (Weg B, B0)
# Arch Linux = von PS5_Vulkan unterstützter Host (docs/GETTING_STARTED.md, CachyOS/Arch).
# Läuft auf dem Mac als linux/amd64 (Rosetta). Enthält nur Host-Werkzeuge; SDK, Mesa und
# Rust-Quellen liegen im gemounteten Ordner /work (= ~/openmcm2-ps5).
FROM --platform=linux/amd64 archlinux:latest

# pacman-Sandbox (Landlock) funktioniert unter Emulation nicht zuverlässig.
RUN sed -i 's/^#\?DisableSandbox.*/DisableSandbox/' /etc/pacman.conf || true; \
    grep -q '^DisableSandbox' /etc/pacman.conf || sed -i '/^\[options\]/a DisableSandbox' /etc/pacman.conf

RUN pacman -Syu --noconfirm --needed \
      base-devel clang llvm llvm-libs lld make cmake ninja meson python python-pip python-mako \
      python-markupsafe python-yaml python-packaging git curl wget unzip tar pkgconf rsync \
      libclc spirv-llvm-translator spirv-tools spirv-headers glslang ccache zlib rustup which zip \
    && pacman -Scc --noconfirm

# Rust nightly + rust-src (build-std), gepinnt auf den Stand, mit dem RUFFLE5 auf Hardware lief
# (docs/findings-2026-10-21.md). Neuere Nightlies (z. B. 2026-12-08) lehnen dessen Target-JSON ab:
# "metadata.standard_library_support and metadata.std are not consistent".
# Bewusst nicht als "nightly" installiert: build-title.sh nimmt dann den Default + RUSTC_BOOTSTRAP=1.
ARG RUST_NIGHTLY=nightly-2026-10-20
ENV RUSTUP_HOME=/opt/rustup CARGO_HOME=/opt/cargo PATH=/opt/cargo/bin:$PATH
RUN rustup toolchain install ${RUST_NIGHTLY} --profile minimal --component rust-src \
    && rustup default ${RUST_NIGHTLY} && rustc -Vv

WORKDIR /work
