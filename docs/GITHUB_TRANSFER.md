# Moving ULTRON and Jarvis to GitHub

This guide takes you from the files on your Mac to an Alfred (Jarvis) app on
your iPhone, built by GitHub. You run every command yourself. Nothing here needs
a password or token written into a file.

You need: a GitHub account, `git` on your Mac, the Jarvis repository, the
`jarvis-ultron.patch` file you were given, and the **iloader** app.

## 1. Put ULTRON on GitHub

1. On github.com, create a new **empty** repository: no README, no license, no
   `.gitignore`. Choose **Private** (recommended).
2. In a terminal, go to the ULTRON folder and check you are on the right branch:

   ```bash
   git branch --show-current
   ```

   It should print `feature/ultron-4.1-audit-installation`.
3. Add the new repository as a remote:

   ```bash
   git remote add origin <ULTRON-repo-URL>
   ```

   Use the `https://` address GitHub shows you. If git says `origin` already
   exists, run `git remote -v` to see where it points.
4. Push the branch:

   ```bash
   git push -u origin feature/ultron-4.1-audit-installation
   ```

   GitHub asks you to sign in. Do that in the browser window or the sign-in
   prompt. Never paste a token into a file in the repository.

## 2. Add ULTRON to the Jarvis repository

1. In a terminal, go to your Jarvis repository folder and put
   `jarvis-ultron.patch` there. Apply it:

   ```bash
   git apply jarvis-ultron.patch
   ```
2. Add ULTRON as a submodule at `ULTRON/`, on the branch you pushed:

   ```bash
   git submodule add -b feature/ultron-4.1-audit-installation <ULTRON-repo-URL> ULTRON
   ```
3. Check it. This prints the commit that Jarvis will be pinned to:

   ```bash
   git -C ULTRON log -1
   ```

   Also check that `ULTRON/ios/UltronKit/Package.swift` exists.
4. Stage and commit. Do not commit `jarvis-ultron.patch` itself unless you want
   it in the repository:

   ```bash
   git add -A
   ```

   ```bash
   git commit -m "Add ULTRON submodule and Jarvis patch"
   ```
5. Push to `main`:

   ```bash
   git push origin main
   ```

The workflow **Build Alfred** (`.github/workflows/build.yml`) starts on every
push to `main`. You can also start it by hand: **Actions > Build Alfred > Run
workflow**. It builds `UltronFFI.xcframework` with Rust, builds the app without
signing it, and packages `Jarvis.ipa`. It stops after 45 minutes.

When it is green, open the repository's **Releases** page. The build is the
release tagged `latest`, titled **Alfred (latest build)**. Download `Jarvis.ipa`
to your Mac and install it on your iPhone with iloader. Each new build replaces
the previous `latest` release.

## 3. If ULTRON is private: a workflow change is needed

The checkout step in `build.yml` is:

```yaml
- uses: actions/checkout@v4
  with:
    submodules: recursive
```

It fetches submodules but has no token. GitHub's built-in token can only read
the Jarvis repository, so a **private** ULTRON submodule fails to download. Do
one of these:

* **Easiest:** make the ULTRON repository public. No workflow change.
* **Keep it private:**
  1. On GitHub, create a fine-grained personal access token. Limit it to the
     ULTRON repository only, with **Contents: Read-only**.
  2. In the Jarvis repository, open **Settings > Secrets and variables >
     Actions** and add a secret named `ULTRON_TOKEN` with that token.
  3. In `build.yml`, add one line to the checkout step:

     ```yaml
     - uses: actions/checkout@v4
       with:
         submodules: recursive
         token: ${{ secrets.ULTRON_TOKEN }}
     ```
  4. Make sure `.gitmodules` uses the `https://` address, not `git@github.com:`.

## 4. First launch on the iPhone

1. Open **Alfred**. It asks for each permission when a feature first needs it:
   microphone, speech recognition, location, photos, camera, calendars,
   reminders and contacts. To answer them all at once, open **Settings** and tap
   **Grant all permissions**. You can change any of them later in iPhone
   **Settings > Alfred**.
2. Add a key: **Settings > AI brain**. Choose a **Provider**, paste your key
   into **Paste API key** and tap **Save key**. Keys are kept in the iPhone
   Keychain.
3. Owner key and Face ID: **Settings > Owner key** shows the **Status**. Alfred
   creates the key when it starts. Risky actions then ask for Face ID. Face ID
   itself is asked the first time you approve something risky. If the status
   says **Needs reset** (for example after Face ID changed), tap **Reset owner
   key**.
4. Screen features need the **Alfred Screen** broadcast. Open Control Center,
   long-press **Screen Recording**, choose **Alfred Screen**, then tap **Start
   Broadcast**. Without it, Alfred can only use your latest screenshot.

More detail: [IPHONE_GUIDE.md](IPHONE_GUIDE.md).

## 5. Troubleshooting

| What you see | What to do |
|---|---|
| The workflow stops with "Add the jarvis-ultron repository at ULTRON/ (git submodule add <its URL> ULTRON) before building." | `ULTRON/ios/UltronKit/Package.swift` is missing. The submodule was not added or not committed. Redo section 2, steps 2 to 5. |
| The first step fails with a "repository not found" or authentication error | ULTRON is private. See section 3. |
| An error about a missing Rust target | The workflow adds `aarch64-apple-ios`, `aarch64-apple-ios-sim` and `aarch64-apple-darwin` itself. On your own Mac, `scripts/build_xcframework.sh` stops with "missing Rust target": run `scripts/install_dependencies.sh` in the ULTRON folder. |
| The build fails later | Open the run in **Actions** and download the **build-log** file. It lists each error. |
| Alfred stops opening after about a week | A free Apple ID signature expires. Download the latest `Jarvis.ipa` again and re-install it with iloader, signing in with your Apple ID. |
