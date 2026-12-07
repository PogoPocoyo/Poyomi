# Notices

Poyomi is licensed under the GNU General Public License v3.0 or later (see `LICENSE`).

It bundles and builds on the following third-party work:

- **Aidoku SDK types** (`engine/vendor/aidoku`) — MIT, see `engine/vendor/LICENSE-aidoku-sdk`. Public SDK host functions in the source engine were adapted from the MIT-licensed `Aidoku/aidoku-rs` test runner.
- **Boa JavaScript engine** (`engine/vendor/boa-engine`) — MIT / Unlicense, see its bundled licence files.
- **Real-ESRGAN `realesr-animevideov3` model** (`Poyomi/Resources/AnimeUpscaler.mlpackage`) — BSD-3-Clause, Copyright (c) 2021 Xintao Wang, from https://github.com/xinntao/Real-ESRGAN. Converted to Core ML with `tools/upscaler/convert.py`; the weights are unchanged apart from being stored as 16-bit floats.
- **Rust crates** pinned in `engine/Cargo.lock`, each under its own licence.
- **Open Library** (https://openlibrary.org) is queried at runtime for covers of books that lack one.

Poyomi does not host, bundle or provide any manga, manhwa or other content. Aidoku sources are third-party plugins that users choose to install from repositories of their own choosing.
