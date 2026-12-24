# Contributing

Small changes are welcome. Keep code comments and UI words short and plain.

## Before you open a pull request

- iOS app changes: build in Xcode and run the simulator tests as shown in [README.md](README.md#test-it). Add or update a test in `Tests/` when you change logic.
- ULTRON changes: run the Rust tests in `ULTRON/`, and the Python tests where they exist.
- ALFRED-Brain changes: run `pytest` and `ruff check .` in `ALFRED-Brain/`.
- Do not commit keys, `iphone.yml`, `ALFRED_CLIENT_USER_IDS_JSON`, or personal data.
- In the pull request, say what changed and how you checked it. If you did not try it on an iPhone, say that.

## Good first changes

- Add cases to the self-check for new failures.
- Improve words in the first-start guide or the consent model.
- Add tests for a bug you found.
- Update the device test checklist after a real iPhone test.
