# Hardware report

Collected on 2026-12-19 with `system_profiler`, `sysctl`, `sw_vers` and `df`.
Serial numbers and hardware UUIDs were deliberately left out.
`scripts/check_environment.sh` prints the current state at any time.

## The development Mac

| Item | Value |
|---|---|
| Model | MacBook Pro (MacBookPro17,1) |
| Chip | Apple M1: 8 CPU cores (4 performance, 4 efficiency), 8 GPU cores |
| Memory | 16 GB unified memory (shared by CPU and GPU), 16 KB pages |
| Graphics | Apple M1 GPU, Metal 4. No discrete GPU; no NVIDIA, so no CUDA |
| Display | Built-in Retina, 2560 × 1600 |
| Storage | 228 GiB, 113 GiB free at the time of the check |
| Operating system | macOS 27.2.1 (build 26B131) |

## Software

| Tool | Version | Notes |
|---|---|---|
| Apple Command Line Tools | installed | Apple clang 21.0.0, git 2.54.0, Swift 6.4.4, `lipo`, `plutil` |
| Xcode | **not installed** | Needed to build and sign the Jarvis app and install it on an iPhone |
| Rust (rustup) | 1.100.1 | Installed during this work with your approval, in `~/.rustup` and `~/.cargo`. Targets: `aarch64-apple-ios`, `aarch64-apple-ios-sim`, `aarch64-apple-darwin` |
| Python | 3.9.6 (system) | Project `.venv`: pip 26.0.1, pydantic 2.13.5, pytest 8.4.2, cryptography 51.0.1 |

Nothing was installed machine-wide, no `sudo` was used, no drivers,
firmware or system settings were changed, and no AI models were downloaded.

## Measurements

| What | Result |
|---|---|
| All test gates, warm build cache (`scripts/run_tests.sh`) | 6.94 s (now includes the sanitizer gate) |
| Clean Mac workspace release build (fresh target directory, crates already downloaded) | 9 s |
| Clean iPhone static library (`aarch64-apple-ios`) | 5 s |
| Clean Simulator static library (`aarch64-apple-ios-sim`) | 6 s |
| Chess solver speed (release build) | about 140,000 positions per second |
| Mate in 5, rook endgame (`8/8/8/8/8/8/1k6/3K3R w`) | 4,442 positions, 0.28 s, 31 MB peak (including Python) |
| No mate in 5, crowded middlegame (Kiwipete) | 379,949 positions, 2.8 s, 49 MB peak |
| Solver memory ceiling | about 150 MB, whatever the budget (table capped at 6M entries) |
| `UltronFFI.xcframework` | 63 MB of static libraries for three platforms; the linker keeps only what the app uses (final app size not measured: needs Xcode) |
| `target/` build cache | 1.2 GB (`cargo clean` removes it) |

## What it means

* **Building and testing**: everything except the app itself builds and tests
  on this Mac, including the iPhone and Simulator static libraries.
* **The iPhone app** needs Xcode (a large App Store download) and an Apple ID.
  With a free Apple ID, apps installed from Xcode stop launching after 7 days
  and must be reinstalled; a paid developer account avoids that.
* **Throttle's VRAM limit**: Apple silicon has no separate video memory. Treat
  `max_vram_mb` as the share of the 16 GB a local model may use. For cloud
  models (Jarvis's usual setup) set it to 0 and reserve 0.
* **Local models on this Mac**: 16 GB of unified memory leaves room for small
  quantized models (roughly 7 to 8 billion parameters at 4-bit) next to the
  system; bigger ones crowd it. This is general guidance; nothing was
  downloaded or benchmarked. A 4-bit 7 to 8 billion parameter model is roughly
  4 to 5 GB on disk (general guidance, not measured here).
* **Local inference and the GPU**: Metal-based local inference (llama.cpp or
  Ollama, MLX, Core ML) can use this M1's GPU. Apple silicon has no CUDA. None
  of these is installed or tested here.
* **On the iPhone**: the kernel is a static library inside the app. The chess
  solver's memory is capped (about 150 MB) and UltronKit's default budget is 2
  million positions, about 15 s at worst on an M1-class chip. iPhone speed was
  not measured. Jarvis requires iOS 17 or newer.
