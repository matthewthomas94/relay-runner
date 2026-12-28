# Third-party notices

Relay Runner's original source, documentation, project artwork, and public product screenshots are distributed under the repository's [MIT License](LICENSE). Third-party components and downloaded models retain the terms below.

This inventory reflects `Package.resolved`, `rust/Cargo.lock`, and the first-run download paths on 2026-08-06, updated for the Rust speech service on 2026-11-13, for the removal of the Python services on 2026-11-15 (RR-487), and for the lip-reading service on 2026-12-23 (RR-657). A release artifact includes this file, Relay Runner's license, and the license files shipped by the resolved Swift packages and by the C++ sources of MLX.

## Compiled into the macOS app

| Component | Resolved version | Use | License |
| --- | --- | --- | --- |
| [FluidAudio](https://github.com/FluidInference/FluidAudio) | 0.17.5 (revision `0b1f462`) | Local Phonon and Parakeet speech recognition and audio processing | Apache License 2.0 |
| [text-processing-rs](https://github.com/FluidInference/text-processing-rs) (`NemoTextProcessing.xcframework`) | 0.3.1, prebuilt static library linked through FluidAudio | Inverse text normalization for transcripts (FST engine) | Apache License 2.0; bundled crates are MIT and/or Apache License 2.0 |
| [Swift Argument Parser](https://github.com/apple/swift-argument-parser) | 1.8.2, transitive through FluidAudio | Command parsing in resolved Swift dependencies | Apache License 2.0 |
| [Sparkle](https://github.com/sparkle-project/Sparkle) | 2.9.3 | Signed in-app updates | Permissive MIT-style license in Sparkle's `LICENSE` |
| [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) | 1.15.0 | Embedded terminal emulator | MIT License |
| [TOMLKit](https://github.com/LebJe/TOMLKit) | 0.6.0 | TOML configuration parsing | MIT License |

Sparkle and SwiftTerm credit additional upstream contributors in their license files. The packaging script copies the resolved checkout licenses rather than replacing those notices with a summary.

text-processing-rs is copyright 2026 FluidInference. It is a Rust port of [NVIDIA NeMo Text Processing](https://github.com/NVIDIA/NeMo-text-processing) (Apache License 2.0), and its FST engine includes compiled grammars derived from NeMo Text Processing. It statically links rustfst, flate2 and other MIT- and/or Apache-2.0-licensed crates; its upstream `NOTICE` and `THIRD-PARTY-LICENSES.md` are authoritative. Because SwiftPM keeps this binary artifact outside `.build/checkouts`, the packaging script's copied license files do not include it; the Apache License 2.0 text shipped for FluidAudio applies.

## Bundled native executables

| Component | Pinned release | Use | License |
| --- | --- | --- | --- |
| [agent-desktop](https://github.com/vercel-labs/agent-desktop) (`agent-desktop`, `agent-desktop-macos-helper`) | 1.0.2, downloaded from the GitHub release and verified against SHA-256 pins in `scripts/fetch-agent-desktop.sh` | Relay Desktop accessibility-tree observation and headless actions, run by Relay Runner.app as its own child | Apache License 2.0 |

agent-desktop is copyright Vercel, Inc. Its binaries are re-signed with Relay Runner's Developer ID so the bundle notarises; the packaging script ships its verified `LICENSE` as `ThirdPartyLicenses/agent-desktop.txt`. Relay Runner exposes only the headless subset of its commands (see [Relay Desktop](docs/specs/relay-desktop.md)).

| Component | Pinned release | Use | License |
| --- | --- | --- | --- |
| [Git](https://git-scm.com) (`Contents/Resources/git`: `git`, `git-remote-http`, `git-sh-i18n--envsubst` and Git's shell helpers) | 2.56.1, built unmodified from the kernel.org source tarball verified against the SHA-256 pin in `scripts/build-git.sh` | The general-tasks repository, the board, worktrees, merges and agents' own `git`, on a Mac without Apple's command line developer tools. A Mac with its own Git at 2.31 or later uses that instead (RR-569) | GNU General Public License version 2; some parts LGPL 2.1 |

Git is copyright Linus Torvalds and the Git contributors. Relay Runner runs it as a separate program and does not link it. The bundled tree carries Git's `COPYING`, `LGPL-2.1` and a `SOURCE.txt` naming the source URL, its checksum and the build flags; `ThirdPartyLicenses/git.txt` repeats `COPYING`. The exact source tarball is published with every release as `git-2.56.1.tar.xz`, and Git security fixes reach users through Relay Runner's own Sparkle updates. Its programs are signed with Relay Runner's Developer ID and the hardened runtime so the bundle notarises.

## Rust crates

The app bundle ships `relay-rs`, `relay-speech`, `relay-orchestrator` and `relay-lipread`, Relay Runner's own Rust helper, speech service, orchestrator daemon and lip-reading service, in `Contents/MacOS`. The block below is generated from `rust/Cargo.lock` by `scripts/rust-licenses`, which also refuses any crate whose license is outside its allow list; GPL-family licenses are never on that list.

<!-- BEGIN GENERATED: Rust crates — run scripts/rust-licenses, do not edit here -->

`relay-rs`, `relay-speech`, `relay-orchestrator` and `relay-lipread` are built from the Cargo workspace in `rust/` with Rust 1.94.1 and statically link the Rust standard library, which is licensed under the Apache License 2.0 or the MIT License at the user's option; the Rust project's [COPYRIGHT](https://github.com/rust-lang/rust/blob/1.94.1/COPYRIGHT) file describes the third-party material it includes.

`rust/Cargo.lock` resolves these crates for `aarch64-apple-darwin`:

| Crate | Version | License (SPDX) |
| --- | --- | --- |
| [aho-corasick](https://crates.io/crates/aho-corasick/1.1.5) | 1.1.5 | Unlicense OR MIT |
| [autocfg](https://crates.io/crates/autocfg/1.5.1) | 1.5.1 | Apache-2.0 OR MIT |
| [base64](https://crates.io/crates/base64/0.23.1) | 0.23.1 | MIT OR Apache-2.0 |
| [base64ct](https://crates.io/crates/base64ct/1.8.3) | 1.8.3 | Apache-2.0 OR MIT |
| [bindgen](https://crates.io/crates/bindgen/0.72.1) | 0.72.1 | BSD-3-Clause |
| [bit-set](https://crates.io/crates/bit-set/0.8.0) | 0.8.0 | Apache-2.0 OR MIT |
| [bit-vec](https://crates.io/crates/bit-vec/0.8.0) | 0.8.0 | Apache-2.0 OR MIT |
| [bitflags](https://crates.io/crates/bitflags/2.13.2) | 2.13.2 | MIT OR Apache-2.0 |
| [bytes](https://crates.io/crates/bytes/1.12.1) | 1.12.1 | MIT |
| [cc](https://crates.io/crates/cc/1.11.1) | 1.11.1 | MIT OR Apache-2.0 |
| [cexpr](https://crates.io/crates/cexpr/0.6.0) | 0.6.0 | Apache-2.0/MIT |
| [cfg-if](https://crates.io/crates/cfg-if/1.0.5) | 1.0.5 | MIT OR Apache-2.0 |
| [clang-sys](https://crates.io/crates/clang-sys/1.9.1) | 1.9.1 | Apache-2.0 |
| [cmake](https://crates.io/crates/cmake/0.1.58) | 0.1.58 | MIT OR Apache-2.0 |
| [core-foundation](https://crates.io/crates/core-foundation/0.10.1) | 0.10.1 | MIT OR Apache-2.0 |
| [core-foundation-sys](https://crates.io/crates/core-foundation-sys/0.8.7) | 0.8.7 | MIT OR Apache-2.0 |
| [crc32fast](https://crates.io/crates/crc32fast/1.5.5) | 1.5.5 | MIT OR Apache-2.0 |
| [darling](https://crates.io/crates/darling/0.24.1) | 0.24.1 | MIT |
| [darling_core](https://crates.io/crates/darling_core/0.24.1) | 0.24.1 | MIT |
| [darling_macro](https://crates.io/crates/darling_macro/0.24.1) | 0.24.1 | MIT |
| [der](https://crates.io/crates/der/0.8.3) | 0.8.3 | Apache-2.0 OR MIT |
| [displaydoc](https://crates.io/crates/displaydoc/0.2.7) | 0.2.7 | MIT OR Apache-2.0 |
| [dyn-clone](https://crates.io/crates/dyn-clone/1.0.20) | 1.0.20 | MIT OR Apache-2.0 |
| [either](https://crates.io/crates/either/1.19.0) | 1.19.0 | MIT OR Apache-2.0 |
| [equivalent](https://crates.io/crates/equivalent/1.0.3) | 1.0.3 | Apache-2.0 OR MIT |
| [errno](https://crates.io/crates/errno/0.3.15) | 0.3.15 | MIT OR Apache-2.0 |
| [fallible-iterator](https://crates.io/crates/fallible-iterator/0.3.0) | 0.3.0 | MIT/Apache-2.0 |
| [fallible-streaming-iterator](https://crates.io/crates/fallible-streaming-iterator/0.1.9) | 0.1.9 | MIT/Apache-2.0 |
| [fancy-regex](https://crates.io/crates/fancy-regex/0.14.0) | 0.14.0 | MIT |
| [fancy-regex](https://crates.io/crates/fancy-regex/0.20.2) | 0.20.2 | MIT |
| [fastrand](https://crates.io/crates/fastrand/2.5.0) | 2.5.0 | Apache-2.0 OR MIT |
| [find-msvc-tools](https://crates.io/crates/find-msvc-tools/0.1.15) | 0.1.15 | MIT OR Apache-2.0 |
| [getrandom](https://crates.io/crates/getrandom/0.4.3) | 0.4.3 | MIT OR Apache-2.0 |
| [glob](https://crates.io/crates/glob/0.3.4) | 0.3.4 | MIT OR Apache-2.0 |
| [half](https://crates.io/crates/half/2.7.1) | 2.7.1 | MIT OR Apache-2.0 |
| [hashbrown](https://crates.io/crates/hashbrown/0.17.1) | 0.17.1 | MIT OR Apache-2.0 |
| [heck](https://crates.io/crates/heck/0.5.0) | 0.5.0 | MIT OR Apache-2.0 |
| [hmac-sha256](https://crates.io/crates/hmac-sha256/1.1.15) | 1.1.15 | ISC |
| [http](https://crates.io/crates/http/1.5.0) | 1.5.0 | MIT OR Apache-2.0 |
| [httparse](https://crates.io/crates/httparse/1.10.1) | 1.10.1 | MIT OR Apache-2.0 |
| [ident_case](https://crates.io/crates/ident_case/1.0.1) | 1.0.1 | MIT/Apache-2.0 |
| [indexmap](https://crates.io/crates/indexmap/2.14.2) | 2.14.2 | Apache-2.0 OR MIT |
| [itertools](https://crates.io/crates/itertools/0.13.0) | 0.13.0 | MIT OR Apache-2.0 |
| [itertools](https://crates.io/crates/itertools/0.15.0) | 0.15.0 | MIT OR Apache-2.0 |
| [itoa](https://crates.io/crates/itoa/1.0.19) | 1.0.19 | MIT OR Apache-2.0 |
| [libc](https://crates.io/crates/libc/0.2.191) | 0.2.191 | MIT OR Apache-2.0 |
| [libloading](https://crates.io/crates/libloading/0.8.9) | 0.8.9 | ISC |
| [libm](https://crates.io/crates/libm/0.2.16) | 0.2.16 | MIT |
| [libsqlite3-sys](https://crates.io/crates/libsqlite3-sys/0.40.0) | 0.40.0 | MIT |
| [lock_api](https://crates.io/crates/lock_api/0.4.14) | 0.4.14 | MIT OR Apache-2.0 |
| [log](https://crates.io/crates/log/0.4.35) | 0.4.35 | MIT OR Apache-2.0 |
| [loqui-g2p](https://crates.io/crates/loqui-g2p/0.4.0) | 0.4.0 | MIT |
| [lzma-rust2](https://crates.io/crates/lzma-rust2/0.15.8) | 0.15.8 | Apache-2.0 |
| [mach-sys](https://crates.io/crates/mach-sys/0.5.4) | 0.5.4 | GPL-3.0 OR Apache-2.0 |
| [matrixmultiply](https://crates.io/crates/matrixmultiply/0.3.11) | 0.3.11 | MIT/Apache-2.0 |
| [memchr](https://crates.io/crates/memchr/2.8.3) | 2.8.3 | Unlicense OR MIT |
| [minimal-lexical](https://crates.io/crates/minimal-lexical/0.2.1) | 0.2.1 | MIT/Apache-2.0 |
| [mlx-internal-macros](https://crates.io/crates/mlx-internal-macros/0.34.0) | 0.34.0 | MIT OR Apache-2.0 |
| [mlx-macros](https://crates.io/crates/mlx-macros/0.34.0) | 0.34.0 | MIT OR Apache-2.0 |
| [mlx-rs](https://crates.io/crates/mlx-rs/0.34.0) | 0.34.0 | MIT OR Apache-2.0 |
| [mlx-sys](https://crates.io/crates/mlx-sys/0.7.0) | 0.7.0 | MIT OR Apache-2.0 |
| [native-tls](https://crates.io/crates/native-tls/0.2.18) | 0.2.18 | MIT OR Apache-2.0 |
| [ndarray](https://crates.io/crates/ndarray/0.17.2) | 0.17.2 | MIT OR Apache-2.0 |
| [nom](https://crates.io/crates/nom/7.1.3) | 7.1.3 | MIT |
| [num-complex](https://crates.io/crates/num-complex/0.4.6) | 0.4.6 | MIT OR Apache-2.0 |
| [num-integer](https://crates.io/crates/num-integer/0.1.47) | 0.1.47 | MIT OR Apache-2.0 |
| [num-traits](https://crates.io/crates/num-traits/0.2.19) | 0.2.19 | MIT OR Apache-2.0 |
| [num_enum](https://crates.io/crates/num_enum/0.7.6) | 0.7.6 | BSD-3-Clause OR MIT OR Apache-2.0 |
| [num_enum_derive](https://crates.io/crates/num_enum_derive/0.7.6) | 0.7.6 | BSD-3-Clause OR MIT OR Apache-2.0 |
| [once_cell](https://crates.io/crates/once_cell/1.21.4) | 1.21.4 | MIT OR Apache-2.0 |
| [ort](https://crates.io/crates/ort/2.0.0-rc.15) | 2.0.0-rc.15 | MIT OR Apache-2.0 |
| [ort-sys](https://crates.io/crates/ort-sys/2.0.0-rc.15) | 2.0.0-rc.15 | MIT OR Apache-2.0 |
| [parking_lot](https://crates.io/crates/parking_lot/0.12.5) | 0.12.5 | MIT OR Apache-2.0 |
| [parking_lot_core](https://crates.io/crates/parking_lot_core/0.9.12) | 0.9.12 | MIT OR Apache-2.0 |
| [paste](https://crates.io/crates/paste/1.0.15) | 1.0.15 | MIT OR Apache-2.0 |
| [pem-rfc7468](https://crates.io/crates/pem-rfc7468/1.0.0) | 1.0.0 | Apache-2.0 OR MIT |
| [percent-encoding](https://crates.io/crates/percent-encoding/2.3.2) | 2.3.2 | MIT OR Apache-2.0 |
| [pin-project-lite](https://crates.io/crates/pin-project-lite/0.2.17) | 0.2.17 | Apache-2.0 OR MIT |
| [pkg-config](https://crates.io/crates/pkg-config/0.3.34) | 0.3.34 | MIT OR Apache-2.0 |
| [prettyplease](https://crates.io/crates/prettyplease/0.2.37) | 0.2.37 | MIT OR Apache-2.0 |
| [proc-macro-crate](https://crates.io/crates/proc-macro-crate/3.5.0) | 3.5.0 | MIT OR Apache-2.0 |
| [proc-macro2](https://crates.io/crates/proc-macro2/1.0.107) | 1.0.107 | MIT OR Apache-2.0 |
| [quote](https://crates.io/crates/quote/1.0.47) | 1.0.47 | MIT OR Apache-2.0 |
| [rawpointer](https://crates.io/crates/rawpointer/0.2.1) | 0.2.1 | MIT/Apache-2.0 |
| [regex](https://crates.io/crates/regex/1.13.1) | 1.13.1 | MIT OR Apache-2.0 |
| [regex-automata](https://crates.io/crates/regex-automata/0.4.18) | 0.4.18 | MIT OR Apache-2.0 |
| [regex-syntax](https://crates.io/crates/regex-syntax/0.8.11) | 0.8.11 | MIT OR Apache-2.0 |
| [rusqlite](https://crates.io/crates/rusqlite/0.42.0) | 0.42.0 | MIT |
| [rustc-hash](https://crates.io/crates/rustc-hash/2.1.5) | 2.1.5 | Apache-2.0 OR MIT |
| [rustix](https://crates.io/crates/rustix/1.1.6) | 1.1.6 | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT |
| [rustls-pki-types](https://crates.io/crates/rustls-pki-types/1.16.0) | 1.16.0 | MIT OR Apache-2.0 |
| [rustversion](https://crates.io/crates/rustversion/1.0.23) | 1.0.23 | MIT OR Apache-2.0 |
| [scopeguard](https://crates.io/crates/scopeguard/1.2.0) | 1.2.0 | MIT OR Apache-2.0 |
| [security-framework](https://crates.io/crates/security-framework/3.7.0) | 3.7.0 | MIT OR Apache-2.0 |
| [security-framework-sys](https://crates.io/crates/security-framework-sys/2.17.0) | 2.17.0 | MIT OR Apache-2.0 |
| [serde](https://crates.io/crates/serde/1.0.229) | 1.0.229 | MIT OR Apache-2.0 |
| [serde_core](https://crates.io/crates/serde_core/1.0.229) | 1.0.229 | MIT OR Apache-2.0 |
| [serde_derive](https://crates.io/crates/serde_derive/1.0.229) | 1.0.229 | MIT OR Apache-2.0 |
| [serde_json](https://crates.io/crates/serde_json/1.0.154) | 1.0.154 | MIT OR Apache-2.0 |
| [shlex](https://crates.io/crates/shlex/1.3.0) | 1.3.0 | MIT OR Apache-2.0 |
| [shlex](https://crates.io/crates/shlex/2.0.1) | 2.0.1 | MIT OR Apache-2.0 |
| [smallvec](https://crates.io/crates/smallvec/1.16.5) | 1.16.5 | MIT OR Apache-2.0 |
| [strsim](https://crates.io/crates/strsim/0.11.1) | 0.11.1 | MIT |
| [strum](https://crates.io/crates/strum/0.28.0) | 0.28.0 | MIT |
| [strum_macros](https://crates.io/crates/strum_macros/0.28.0) | 0.28.0 | MIT |
| [syn](https://crates.io/crates/syn/2.0.119) | 2.0.119 | MIT OR Apache-2.0 |
| [syn](https://crates.io/crates/syn/3.0.10) | 3.0.10 | MIT OR Apache-2.0 |
| [tempfile](https://crates.io/crates/tempfile/3.27.0) | 3.27.0 | MIT OR Apache-2.0 |
| [thiserror](https://crates.io/crates/thiserror/2.0.21) | 2.0.21 | MIT OR Apache-2.0 |
| [thiserror-impl](https://crates.io/crates/thiserror-impl/2.0.21) | 2.0.21 | MIT OR Apache-2.0 |
| [tinyvec](https://crates.io/crates/tinyvec/1.13.3) | 1.13.3 | Zlib OR Apache-2.0 OR MIT |
| [toml_datetime](https://crates.io/crates/toml_datetime/1.1.3+spec-1.1.0) | 1.1.3+spec-1.1.0 | MIT OR Apache-2.0 |
| [toml_edit](https://crates.io/crates/toml_edit/0.25.22+spec-1.1.0) | 0.25.22+spec-1.1.0 | MIT OR Apache-2.0 |
| [toml_parser](https://crates.io/crates/toml_parser/1.1.7+spec-1.1.0) | 1.1.7+spec-1.1.0 | MIT OR Apache-2.0 |
| [tracing](https://crates.io/crates/tracing/0.1.44) | 0.1.44 | MIT |
| [tracing-core](https://crates.io/crates/tracing-core/0.1.36) | 0.1.36 | MIT |
| [unicode-ident](https://crates.io/crates/unicode-ident/1.0.27) | 1.0.27 | (MIT OR Apache-2.0) AND Unicode-3.0 |
| [unicode-normalization](https://crates.io/crates/unicode-normalization/0.1.26) | 0.1.26 | (MIT OR Apache-2.0) AND Unicode-3.0 |
| [ureq](https://crates.io/crates/ureq/3.5.2) | 3.5.2 | MIT OR Apache-2.0 |
| [ureq-proto](https://crates.io/crates/ureq-proto/0.7.1) | 0.7.1 | MIT OR Apache-2.0 |
| [utf8-zero](https://crates.io/crates/utf8-zero/0.8.1) | 0.8.1 | MIT OR Apache-2.0 |
| [vcpkg](https://crates.io/crates/vcpkg/0.2.15) | 0.2.15 | MIT/Apache-2.0 |
| [webpki-root-certs](https://crates.io/crates/webpki-root-certs/1.0.12) | 1.0.12 | CDLA-Permissive-2.0 |
| [winnow](https://crates.io/crates/winnow/1.0.5) | 1.0.5 | MIT |
| [zerocopy](https://crates.io/crates/zerocopy/0.8.66) | 0.8.66 | BSD-2-Clause OR Apache-2.0 OR MIT |
| [zerocopy-derive](https://crates.io/crates/zerocopy-derive/0.8.66) | 0.8.66 | BSD-2-Clause OR Apache-2.0 OR MIT |
| [zeroize](https://crates.io/crates/zeroize/1.9.1) | 1.9.1 | Apache-2.0 OR MIT |
| [zip](https://crates.io/crates/zip/2.4.2) | 2.4.2 | MIT |
| [zmij](https://crates.io/crates/zmij/1.0.23) | 1.0.23 | MIT |

<!-- END GENERATED: Rust crates -->

`libsqlite3-sys` compiles in the [SQLite](https://sqlite.org/copyright.html) amalgamation, which is in the public domain.

`webpki-root-certs` is used only by the `ort-sys` build script, which downloads ONNX Runtime while `relay-speech` and `relay-lipread` are compiled; nothing of it is linked into or shipped with the app. `scripts/rust-licenses` allows its CDLA-Permissive-2.0 licence for that use only.

`relay-speech` also links or embeds material that is not a Rust crate. None of it is GPL-licensed; the espeak-ng phonemiser of the earlier Python speech service is not part of it.

| Component | Version | Use | License |
| --- | --- | --- | --- |
| [ONNX Runtime](https://github.com/microsoft/onnxruntime) | 1.31.0, the static library `ort-sys` 2.0.0-rc.15 downloads from the `ort` maintainers' build (`cdn.pyke.io`) and checks against the SHA-256 recorded in the crate | Runs the Kokoro model on the CPU | MIT License; Microsoft's `ThirdPartyNotices.txt` for ONNX Runtime lists the libraries compiled into it |
| misaki G2P lexicons and English rules, embedded in `loqui-g2p` 0.4.0 ([Awakened-Labs/loqui@717691a](https://github.com/Awakened-Labs/loqui/tree/717691aadf67408c85d87dc33e5d1d77b2ea4b4d/crates/loqui-g2p)) | misaki 0.9.4 | Turns text into phonemes | Apache License 2.0 ([hexgrad/misaki](https://github.com/hexgrad/misaki)) |
| spaCy English tokenizer rules, embedded in `loqui-g2p` | spaCy 3.8.16 | Splits text into tokens before phonemisation | MIT License ([explosion/spaCy](https://github.com/explosion/spaCy)) |
| English grapheme-to-phoneme models, embedded in `loqui-g2p` | [PeterReid/graphemes_to_phonemes_en_us](https://huggingface.co/PeterReid/graphemes_to_phonemes_en_us) and `_en_gb` | Pronounces words outside the lexicon | Apache License 2.0 |

`loqui-g2p`'s `NOTICE` at that commit is authoritative for its embedded data; its part-of-speech tagger weights are the crate authors' own, under the crate's MIT License. The Kokoro model `relay-speech` runs is downloaded to user storage and listed under [Downloaded speech models](#downloaded-speech-models).

## Lip reading (relay-lipread)

`rust/relay-lipread` is Relay Runner's Rust port of an open-vocabulary lip-reading model (RR-654). The app bundle ships it as `Contents/MacOS/relay-lipread` (RR-657); its crates are in the table above. Its models are neither in this repository nor in the app: the app downloads them when the user chooses to use TrueWhisper (RR-659), and they are listed under [Downloaded speech models](#downloaded-speech-models).

The model code is ported from the Python engine of Speechless at commit `4daee8985574f964437d9e2fedc8a8fbed4e52a6`, which combines these works, except for the last two rows:

| Ported code | Origin | License |
| --- | --- | --- |
| Incremental beam search; phrase detection, 25 fps resampling and preview scheduling; the punctuation stage and its guard | [Speechless](https://github.com/andytyler/speechless), Copyright (c) 2026 Andy Tyler | MIT License |
| Transformer decoder and dictionary handling; face alignment, crops and anchor smoothing | [Ghostwriter](https://github.com/at-src/ghostwriter-kw/tree/9762f3bbbc4115a8cab107250399f33b22aa16bf), Copyright (c) 2026 Ghostwriter contributors | MIT License |
| Encoder | [FLARE](https://github.com/jxzhanggg/FLARE), Copyright (c) 2026 Jing-Xuan Zhang | MIT License |
| Encoder frontend | [ConvNeXt](https://github.com/facebookresearch/ConvNeXt), Copyright (c) Meta Platforms, Inc. and affiliates | MIT License |
| Conformer layers | [Hugging Face Transformers](https://github.com/huggingface/transformers/tree/v4.42.4), Copyright 2018- The Hugging Face team, 2024 The Qwen team, Alibaba Group and the HuggingFace Inc. team, 2023 Mistral AI and the HuggingFace Inc. team, 2022 EleutherAI and the HuggingFace Inc. team. All rights reserved | Apache License 2.0; adapted by FLARE and rewritten in Rust for MLX here |
| Training of the personal adapter: augmentation, loss, optimiser settings, learning-rate schedule and epochs | [Silent Dictation](https://github.com/KeWang0622/silent-dictation/blob/23e266193062e27692a6a5ebdc4398ecdc47589b/silentdict/train.py), Copyright 2026 Ke Wang and Silent Dictation contributors | Apache License 2.0; `silentdict/train.py` and `batch_loss` of `silentdict/flare/reader.py`, changed and rewritten in Rust for MLX here |
| `src/pieces.tsv`, the tokenizer's pieces and scores | `spm_unigram1000.vocab` of [FLARE](https://github.com/jxzhanggg/FLARE/tree/7c8f76c788a01f9270a3badfd2eeab45a979c44a), Copyright (c) 2026 Jing-Xuan Zhang | MIT License |

`mlx-sys` compiles in these C and C++ sources, which `rust/relay-lipread/native/mlx-pins.cmake` pins. MLX's compiled Metal shaders ship beside them as `Contents/Resources/mlx.metallib`. The packaging script copies each component's license file to `ThirdPartyLicenses`, except PocketFFT's, which has none of its own:

| Component | Version | License |
| --- | --- | --- |
| [MLX](https://github.com/ml-explore/mlx) | 0.32.2 (`1f8e74e3`), Copyright © 2023 Apple Inc. | MIT License |
| [mlx-c](https://github.com/ml-explore/mlx-c) | 0.7.0 (`a341b492`), Copyright (c) 2023 ml-explore | MIT License |
| [metal-cpp](https://developer.apple.com/metal/cpp/) | macOS 26, Copyright © 2024 Apple Inc. | Apache License 2.0 |
| [PocketFFT](https://gitlab.mpcdf.mpg.de/mtr/pocketfft), in MLX | as in MLX 0.32.2 | BSD 3-Clause License, below |
| [{fmt}](https://github.com/fmtlib/fmt) | 12.1.0, Copyright (c) 2012 - present, Victor Zverovich and {fmt} contributors | MIT License, with an exception for compiled code |
| [JSON for Modern C++](https://github.com/nlohmann/json) | 3.11.3, Copyright (c) 2013-2022 Niels Lohmann | MIT License |
| [gguflib](https://github.com/antirez/gguf-tools) | `8fa6eb65`, Copyright (c) 2022 Georgi Gerganov; its `fp16.c` is from [FP16](https://github.com/Maratyszcza/FP16), Copyright (c) 2017 Facebook Inc. and Georgia Institute of Technology, Copyright 2019 Google LLC | MIT License |

`relay-lipread` also links ONNX Runtime, the same static library as `relay-speech` and under the same terms (see [Rust crates](#rust-crates)). It runs the punctuation model.

The Apache License 2.0 text is under [Rune Icons](#rune-icons). The MIT License text, for each copyright holder named above:

```text
Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

PocketFFT's notice:

```text
Copyright (C) 2010-2022 Max-Planck-Society
Copyright (C) 2019-2020 Peter Bell

For the odd-sized DCT-IV transforms:
  Copyright (C) 2003, 2007-14 Matteo Frigo
  Copyright (C) 2003, 2007-14 Massachusetts Institute of Technology

Authors: Martin Reinecke, Peter Bell

All rights reserved.

Redistribution and use in source and binary forms, with or without modification,
are permitted provided that the following conditions are met:

* Redistributions of source code must retain the above copyright notice, this
  list of conditions and the following disclaimer.
* Redistributions in binary form must reproduce the above copyright notice, this
  list of conditions and the following disclaimer in the documentation and/or
  other materials provided with the distribution.
* Neither the name of the copyright holder nor the names of its contributors may
  be used to endorse or promote products derived from this software without
  specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR
ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## Python packages of earlier releases

Since RR-487 Relay Runner installs no Python packages and downloads no Python interpreter. Releases before it installed packages from PyPI into `~/Library/Application Support/relay-runner/services/.venv/` at first run: up to RR-481 the Python speech stack (NumPy, ONNX Runtime, kokoro-onnx and huggingface_hub), whose transitive dependencies included the GPL-3.0-or-later `phonemizer-fork` and espeak-ng (`espeakng-loader`), and could download a [python-build-standalone](https://github.com/astral-sh/python-build-standalone) CPython into `~/Library/Application Support/relay-runner/python`. None of them was committed to this repository, compiled into the app or included in the signed app bundle or DMG. The first setup run of a current release removes both folders; see [Upgrading from a release with Python services](docs/fresh-install.md#upgrading-from-a-release-with-python-services).

## Downloaded speech models

| Model or data | Source | License / attribution |
| --- | --- | --- |
| Phonon 2 Core ML | [FluidInference/phonon-2-coreml](https://huggingface.co/FluidInference/phonon-2-coreml), pinned to revision `a812a0df` | Creative Commons Attribution 4.0; Fluid Inference |
| Parakeet TDT v2 Core ML | [FluidInference/parakeet-tdt-0.6b-v2-coreml](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v2-coreml) | Creative Commons Attribution 4.0; converted by Fluid Inference from NVIDIA Parakeet |
| Parakeet TDT v3 Core ML | [FluidInference/parakeet-tdt-0.6b-v3-coreml](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml) | Creative Commons Attribution 4.0; converted by Fluid Inference from NVIDIA Parakeet |
| Kokoro v1.0 ONNX and voice data | [fastrtc/kokoro-onnx](https://huggingface.co/fastrtc/kokoro-onnx) and [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) | Preserve the download repository's notice and the upstream Kokoro Apache License 2.0 attribution |
| FLARE Large lip-reading model: `encoder.safetensors`, `decoder.safetensors`, `manifest.json` and `dict.wrd.txt` | Hosted copy: [hidmat/relay-lipread](https://huggingface.co/hidmat/relay-lipread), revision `f7a1b3bc9e8ab3f31bd005cdb85cd580ea4e2a96`. Original weights: [Anony94/FLARE-checkpoints](https://huggingface.co/Anony94/FLARE-checkpoints), revision `4274a85d71186eda7ac425e13e0de27596b3265a`; code: [jxzhanggg/FLARE](https://github.com/jxzhanggg/FLARE) | MIT License, Copyright (c) 2026 Jing-Xuan Zhang. An unofficial conversion for Relay Runner: only the encoder and decoder weights, as 16-bit floats. Part of the video it was trained on (LRS2 and AVYT-talking) is licensed for non-commercial research only |
| Punctuation model for lip reading: `english.onnx` and `english.model` (upstream `punct_cap_seg_en.onnx` and `spe_32k_lc_en.model`) | [1-800-BAD-CODE/punctuation_fullstop_truecase_english](https://huggingface.co/1-800-BAD-CODE/punctuation_fullstop_truecase_english), revision `b26fd1c40e88678859048898218ea4edcc24c84a`, downloaded from there unchanged | Apache License 2.0 |

Models download to user storage and are not committed to this repository. Model cards are the authoritative source for use restrictions, attribution wording, and changes made after this inventory date.

## Fonts, icons, and provider products

The app bundles the Regular and SemiBold weights of [Bai Jamjuree](https://github.com/cadsondemak/Bai-Jamjuree) (Copyright 2018 Bai Jamjuree), obtained from [Google Fonts](https://github.com/google/fonts/tree/main/ofl/baijamjuree) and licensed under the SIL Open Font License 1.1. The license ships beside the fonts as `BaiJamjuree-OFL.txt` in the app's resource bundle. If the bundled fonts cannot be registered, the app deterministically uses macOS system fonts. Apple system fonts and SF Symbols are referenced through platform APIs and are not redistributed as repository font files.

The app icon, tray artwork, onboarding key illustrations, DMG artwork, and README screenshots have no separate third-party attribution marker in the repository and are covered by the project license. Contributors must not add proprietary artwork or font binaries without an explicit compatible license and notice.

Codex, ChatGPT, Claude, Claude Code, macOS, and Xcode are separate products governed by their vendors' terms. Relay Runner does not redistribute the Codex or Claude model services. Onboarding may invoke an official provider installer when the corresponding local CLI is missing.

## Rune Icons

| Component | Pinned version | Use | License |
| --- | --- | --- | --- |
| [Rune Icons](https://github.com/Runeicons/runeicons) | Commit `0da26cdcd73929f4d0749050d38f11f6b8c682ca`, the outline SVGs under `public/normal/` named in `scripts/generate-lucide-icons.py` and `ios/scripts/generate-lucide-icons.py` | Interface icons of the Mac app and the Relay Remote iPhone app, compiled in as path data in `Sources/relay-runner/Board/LucideIcons.generated.swift` and `ios/RelayRemote/DesignSystem/Lucide/LucideIcons.generated.swift` | Apache License 2.0 |

The generators copy each icon's SVG path data without changing its geometry and leave out the whole-viewBox clip group some files carry. `LucideIcon.swift` draws the icons in the current text colour with a 1.5 stroke instead of Rune's 2. Some icons appear under a different name in the app; each generator lists the Rune icon behind every name. Only Rune's icons are used, which Part 1 of its license places under the Apache License 2.0 with no additional conditions; none of its site software or brand logos is included. Rune's `LICENSE` at that commit follows in full:

```text
Rune Icons License

Copyright (c) 2026 Rune Icons Team

This repository is covered by two licenses, depending on what you use. Third-party brand
logos are not covered by either of them (see Part 3).

================================================================================
Part 1. The Icons: Apache License 2.0
================================================================================

The Icons are free to use under the Apache License, Version 2.0 (reproduced in
full below), with no additional conditions.

"Icons" means the icon artwork and the files that distribute it:

  - public/normal/, public/duotone/, public/fill/, public/pixelated/,
    public/glass-icons/ and public/sprites/
  - lib/icons/
  - packages/ (the Rune Icons packages, plugins and extensions), except the third-party
    brand logos described in Part 3

You may use, copy, modify, and redistribute the Icons, including for
commercial purposes, as permitted by the Apache License, Version 2.0.

================================================================================
Part 2. Everything else: Apache License 2.0 + Attribution + Commons Clause
================================================================================

Everything in this repository that is not an Icon (the "Site Software"),
including the landing page and its designs, the UI components, the animations
and motion code, the icon page and editor, and all other website source code
and assets, is licensed under the Apache License, Version 2.0, subject to the
Attribution Requirement and the Commons Clause License Condition v1.0 below. If
these conditions conflict with the Apache License, these conditions prevail.

Attribution Requirement

Any project that ships any part of the Site Software must credit the Rune Icons
Team with a visible link to https://runeicons.com, placed where a visitor or
user can find it, such as a site footer, an about page, a credits screen or a
README, for example: "Built with Rune Icons by the Rune Icons Team
(https://runeicons.com)". The credit and the copyright notice above must not be
removed from the source you copied.

Commons Clause License Condition v1.0

The Software is provided to you by the Licensor under the License, as defined
below, subject to the following condition.

Without limiting other conditions in the License, the grant of rights under the
License will not include, and the License does not grant to you, the right to
Sell the Software.

For purposes of the foregoing, "Sell" means practicing any or all of the rights
granted to you under the License to provide to third parties, for a fee or
other consideration (including without limitation fees for hosting or
consulting/support services related to the Software), a product or service
whose value derives, entirely or substantially, from the functionality of the
Software. This includes selling, sublicensing, or redistributing the landing
page designs, components, or animations themselves, whether alone, in a
bundle, in a template or UI kit, or as a ported version.

You may use the Site Software, including for any commercial purpose, as part
of an application, website, or product whose value does not derive
substantially from the Site Software itself.

Software: Rune Icons Site Software (everything except the Icons)
License: Apache License, Version 2.0
Licensor: Rune Icons Team

================================================================================
Part 3. Third-party brand logos: not covered by this license
================================================================================

The brand logos in public/brand-logos/ and in packages/ (including the svg/, assets/brands/,
and generated brand data of the Rune Icons packages) are logos and trademarks of their
respective owners. They are neither Icons nor Site Software, and neither license above applies
to them. Each logo keeps the license it was published under, listed in
constants/brand-logos.ts, and remains subject to its owner's trademark rights and brand
guidelines. See public/brand-logos/NOTICE.md.

No Warranty

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

--------------------------------------------------------------------------------

                                 Apache License
                           Version 2.0, January 2004
                        http://www.apache.org/licenses/

   TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION

   1. Definitions.

      "License" shall mean the terms and conditions for use, reproduction,
      and distribution as defined by Sections 1 through 9 of this document.

      "Licensor" shall mean the copyright owner or entity authorized by
      the copyright owner that is granting the License.

      "Legal Entity" shall mean the union of the acting entity and all
      other entities that control, are controlled by, or are under common
      control with that entity. For the purposes of this definition,
      "control" means (i) the power, direct or indirect, to cause the
      direction or management of such entity, whether by contract or
      otherwise, or (ii) ownership of fifty percent (50%) or more of the
      outstanding shares, or (iii) beneficial ownership of such entity.

      "You" (or "Your") shall mean an individual or Legal Entity
      exercising permissions granted by this License.

      "Source" form shall mean the preferred form for making modifications,
      including but not limited to software source code, documentation
      source, and configuration files.

      "Object" form shall mean any form resulting from mechanical
      transformation or translation of a Source form, including but
      not limited to compiled object code, generated documentation,
      and conversions to other media types.

      "Work" shall mean the work of authorship, whether in Source or
      Object form, made available under the License, as indicated by a
      copyright notice that is included in or attached to the work
      (an example is provided in the Appendix below).

      "Derivative Works" shall mean any work, whether in Source or Object
      form, that is based on (or derived from) the Work and for which the
      editorial revisions, annotations, elaborations, or other modifications
      represent, as a whole, an original work of authorship. For the purposes
      of this License, Derivative Works shall not include works that remain
      separable from, or merely link (or bind by name) to the interfaces of,
      the Work and Derivative Works thereof.

      "Contribution" shall mean any work of authorship, including
      the original version of the Work and any modifications or additions
      to that Work or Derivative Works thereof, that is intentionally
      submitted to Licensor for inclusion in the Work by the copyright owner
      or by an individual or Legal Entity authorized to submit on behalf of
      the copyright owner. For the purposes of this definition, "submitted"
      means any form of electronic, verbal, or written communication sent
      to the Licensor or its representatives, including but not limited to
      communication on electronic mailing lists, source code control systems,
      and issue tracking systems that are managed by, or on behalf of, the
      Licensor for the purpose of discussing and improving the Work, but
      excluding communication that is conspicuously marked or otherwise
      designated in writing by the copyright owner as "Not a Contribution."

      "Contributor" shall mean Licensor and any individual or Legal Entity
      on behalf of whom a Contribution has been received by Licensor and
      subsequently incorporated within the Work.

   2. Grant of Copyright License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      copyright license to reproduce, prepare Derivative Works of,
      publicly display, publicly perform, sublicense, and distribute the
      Work and such Derivative Works in Source or Object form.

   3. Grant of Patent License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      (except as stated in this section) patent license to make, have made,
      use, offer to sell, sell, import, and otherwise transfer the Work,
      where such license applies only to those patent claims licensable
      by such Contributor that are necessarily infringed by their
      Contribution(s) alone or by combination of their Contribution(s)
      with the Work to which such Contribution(s) was submitted. If You
      institute patent litigation against any entity (including a
      cross-claim or counterclaim in a lawsuit) alleging that the Work
      or a Contribution incorporated within the Work constitutes direct
      or contributory patent infringement, then any patent licenses
      granted to You under this License for that Work shall terminate
      as of the date such litigation is filed.

   4. Redistribution. You may reproduce and distribute copies of the
      Work or Derivative Works thereof in any medium, with or without
      modifications, and in Source or Object form, provided that You
      meet the following conditions:

      (a) You must give any other recipients of the Work or
          Derivative Works a copy of this License; and

      (b) You must cause any modified files to carry prominent notices
          stating that You changed the files; and

      (c) You must retain, in the Source form of any Derivative Works
          that You distribute, all copyright, patent, trademark, and
          attribution notices from the Source form of the Work,
          excluding those notices that do not pertain to any part of
          the Derivative Works; and

      (d) If the Work includes a "NOTICE" text file as part of its
          distribution, then any Derivative Works that You distribute must
          include a readable copy of the attribution notices contained
          within such NOTICE file, excluding those notices that do not
          pertain to any part of the Derivative Works, in at least one
          of the following places: within a NOTICE text file distributed
          as part of the Derivative Works; within the Source form or
          documentation, if provided along with the Derivative Works; or,
          within a display generated by the Derivative Works, if and
          wherever such third-party notices normally appear. The contents
          of the NOTICE file are for informational purposes only and
          do not modify the License. You may add Your own attribution
          notices within Derivative Works that You distribute, alongside
          or as an addendum to the NOTICE text from the Work, provided
          that such additional attribution notices cannot be construed
          as modifying the License.

      You may add Your own copyright statement to Your modifications and
      may provide additional or different license terms and conditions
      for use, reproduction, or distribution of Your modifications, or
      for any such Derivative Works as a whole, provided Your use,
      reproduction, and distribution of the Work otherwise complies with
      the conditions stated in this License.

   5. Submission of Contributions. Unless You explicitly state otherwise,
      any Contribution intentionally submitted for inclusion in the Work
      by You to the Licensor shall be under the terms and conditions of
      this License, without any additional terms or conditions.
      Notwithstanding the above, nothing herein shall supersede or modify
      the terms of any separate license agreement you may have executed
      with Licensor regarding such Contributions.

   6. Trademarks. This License does not grant permission to use the trade
      names, trademarks, service marks, or product names of the Licensor,
      except as required for describing the origin of the Work and
      reproducing the content of the NOTICE file.

   7. Disclaimer of Warranty. Unless required by applicable law or
      agreed to in writing, Licensor provides the Work (and each
      Contributor provides its Contributions) on an "AS IS" BASIS,
      WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
      implied, including, without limitation, any warranties or conditions
      of TITLE, NON-INFRINGEMENT, MERCHANTABILITY, or FITNESS FOR A
      PARTICULAR PURPOSE. You are solely responsible for determining the
      appropriateness of using or redistributing the Work and assume any
      risks associated with Your exercise of permissions under this License.

   8. Limitation of Liability. In no event and under no legal theory,
      whether in tort (including negligence), contract, or otherwise,
      unless required by applicable law (such as deliberate and grossly
      negligent acts) or agreed to in writing, shall any Contributor be
      liable to You for damages, including any direct, indirect, special,
      incidental, or consequential damages of any character arising as a
      result of this License or out of the use or inability to use the
      Work (including but not limited to damages for loss of goodwill,
      work stoppage, computer failure or malfunction, or any and all
      other commercial damages or losses), even if such Contributor
      has been advised of the possibility of such damages.

   9. Accepting Warranty or Additional Liability. While redistributing
      the Work or Derivative Works thereof, You may accept and charge a
      fee for, acceptance of support, warranty, indemnity, or other
      liability obligations and/or rights consistent with this License.
      However, in accepting such obligations, You may act only on Your
      own behalf and on Your sole responsibility, not on behalf of any
      other Contributor, and only if You agree to indemnify, defend,
      and hold each Contributor harmless for any liability incurred by,
      or claims asserted against, such Contributor by reason of your
      accepting any such warranty or additional liability.

   END OF TERMS AND CONDITIONS

   APPENDIX: How to apply the Apache License to your work.

      To apply the Apache License to your work, attach the following
      boilerplate notice, with the fields enclosed by brackets "[]"
      replaced with your own identifying information. (Don't include
      the brackets!)  The text should be enclosed in the appropriate
      comment syntax for the file format. We also recommend that a
      file or class name and description of purpose be included on the
      same "printed page" as the copyright notice for easier
      identification within third-party archives.

   Copyright 2026 Rune Icons Team

   Licensed under the Apache License, Version 2.0 (the "License");
   you may not use this file except in compliance with the License.
   You may obtain a copy of the License at

       http://www.apache.org/licenses/LICENSE-2.0

   Unless required by applicable law or agreed to in writing, software
   distributed under the License is distributed on an "AS IS" BASIS,
   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
   implied. See the License for the specific language governing
   permissions and limitations under the License.
```

## Build-only tooling

`dmgbuild`, GitHub Actions, Xcode, and the macOS command-line tools are used to build or publish artifacts but are not redistributed as Relay Runner application code. Their own licenses and service terms still apply to the build environment.

If an attribution or license is incomplete, open a documentation issue. For a confidential licensing or security concern, use the route in [SECURITY.md](SECURITY.md).
