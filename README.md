<div align="center">
  <img src="docs/assets/icon.png" width="120" alt="ClaudeMeter icon">
  <h1>ClaudeMeter</h1>
  <p>A tiny <strong>native macOS menu bar app</strong> that shows your
  <strong>Claude Code usage at a glance</strong> — session limit, weekly
  limit, and today's estimated token cost — without opening Claude Code and
  typing <code>/usage</code>.</p>
  <p>Fully native: Swift + AppKit/SwiftUI, built with SwiftPM, zero external
  dependencies and no telemetry.</p>
</div>

## What it shows

**In the menu bar:** a small gauge that fills as you use your 5-hour session
quota, tinted along a heat scale (green → yellow → orange → red), with the
used percentage next to it. On plans that have weekly limits but no 5-hour
session limit, the gauge tracks the weekly all-models limit instead.

<p align="center">
  <img src="docs/assets/panel.png" width="340" alt="ClaudeMeter panel showing session and weekly limits, today's per-model cost, and settings">
</p>

**In the panel (click the gauge):**

- **Session · 5 hours** — used %, progress bar, and a "resets in 2h 14m" countdown
  (hidden on plans without a 5-hour session limit)
- **Weekly · all models** — used %, progress bar, and reset countdown
- **Today** — per-model token totals and estimated cost, computed locally from your
  `~/.claude/projects/**/*.jsonl` transcripts
- A **status dot** in the header shows data health: green = data fresh,
  yellow = temporary issue (last good data stays on screen), red = error.
  Hover it for details.
- Settings: refresh interval (1 – 10 min), language (auto / Türkçe / English),
  launch at login, status line setup

The panel language follows your system locale by default and can be switched manually.

The limits come from Claude Code's documented
[status line](https://code.claude.com/docs/en/statusline) data — no
credentials are read and no request is made to Anthropic. This needs a
one-time [setup](#setup).

## Install

Download the latest `.dmg` from the
[Releases](https://github.com/kadiraydinli/claude-meter/releases) page, open
it, and drag `ClaudeMeter.app` to `/Applications`.

### Unsigned builds — first-launch note

Release artifacts are **not code-signed with an Apple Developer ID or
notarized** — they are only ad-hoc signed by the build script. Gatekeeper may
say the developer can't be verified, or even that the app "is damaged",
because of the quarantine flag macOS adds to downloaded files. Either allow
it via **System Settings → Privacy & Security → "Open Anyway"**, or clear the
flag in Terminal:

```sh
xattr -cr /Applications/ClaudeMeter.app
```

Building from source on your own machine (below) triggers no such warning,
since there is no quarantine flag to clear.

## Setup

Claude Code passes a `rate_limits` object (the 5-hour and 7-day windows, each
with a used percentage and a reset time) to whatever command is configured as
its status line. ClaudeMeter registers itself as that command, so the limits
reach the app without any sign-in.

Until this is done, the panel shows a **Set up** button. Clicking it adds a
`statusLine` entry to `~/.claude/settings.json` that runs
`ClaudeMeter --statusline`; a backup of the previous file is kept in
`~/Library/Application Support/ClaudeMeter/`.

- **Already have a status line?** It keeps working: ClaudeMeter runs it and
  shows its output unchanged.
- **No status line yet?** Claude Code shows a compact line such as
  `5h 12% · 7d 82%`.
- **Changed your mind?** Remove it from the panel's settings; your previous
  status line is restored.
- **Moved the app?** Run the setup again — the command points at the app's
  path. For the same reason, setup is refused while the app runs straight
  from the disk image; move it to the Applications folder first.

The numbers appear after Claude Code's next response.

## Build from source

Requires Xcode / Swift toolchain (macOS 14+, Apple Silicon).

```sh
swift test              # run the test suite (ClaudeMeterCore)
bash scripts/package.sh # → dist/ClaudeMeter.app and dist/ClaudeMeter_<version>_aarch64.dmg
```

`scripts/package.sh` builds a release binary (`swift build -c release`),
assembles `dist/ClaudeMeter.app`, ad-hoc code-signs it, and wraps it in a
`.dmg` — the same steps CI runs on every push.

## How it works

| Piece | Source | Notes |
|---|---|---|
| Limit percentages | Claude Code's [status line](https://code.claude.com/docs/en/statusline) data: `ClaudeMeter --statusline` receives `rate_limits` and writes it to `~/Library/Application Support/ClaudeMeter/usage.json` | Documented by Anthropic. Local file only — no credentials, no network |
| Today's tokens/cost | Local JSONL transcript scan with message de-duplication. The first scan after launch streams today's files; later ones only read newly appended lines | Cost is an estimate from a built-in price table: per model version, 5-minute vs 1-hour cache writes, fast mode, priced per request |

### Limitations

- Data updates only **while Claude Code is running**, and only after its first
  response in a session. Otherwise the last known values stay on screen; a
  window whose reset time has passed shows 0%.
- **Per-model weekly limits** are not available: the documented status line
  data only carries the 5-hour and 7-day windows.
- According to Claude Code's docs, this data is present for claude.ai **Pro,
  Max and Ultra** subscribers.

## Security & privacy

No credentials are read — no Keychain access, no OAuth token — and no
request is made to Anthropic. The only network destination is
`api.github.com`, which the app asks once a day for the latest release tag
(version metadata only, no credentials attached) to show an update notice.

Local files the app reads:

- Claude Code's transcripts under `~/.claude/projects` — today's tokens and
  cost
- `~/.claude.json` — the account email shown in the panel header
- `~/Library/Application Support/ClaudeMeter/usage.json` — its own file,
  filled in by the status line command

It writes only to its own data folder and its preferences.
`~/.claude/settings.json` is modified only when you click **Set up** or
**Remove** for the status line. There is no analytics or telemetry of any
kind.

## Requirements

- **Claude Code installed** on the same machine, with the one-time
  [setup](#setup) done. The app never asks for your password.
- A claude.ai subscription whose limits Claude Code reports (Pro, Max or
  Ultra, per the docs).
- macOS 14 (Sonoma) or later, Apple Silicon.

## Settings

Available from the panel: refresh interval (1, 2, 5, or 10 minutes),
language (auto / Türkçe / English), "Launch at login" (registered via
`SMAppService`, macOS's login-item API), and setting up or removing the
status line.

The limits are picked up from the local status line file within seconds of
Claude Code updating it. Today's tokens and cost come from the local
transcript scan, which runs on the refresh interval, whenever you open the
panel, when you press **Refresh**, and at midnight. Refresh can't make
Claude Code report newer limits; the panel's footer shows when it last did.

macOS ties the login item to the copy of the app that registered it, so
enable "Launch at login" from the copy in the Applications folder. If macOS
needs your approval, the panel says so and offers a button that opens
System Settings › General › Login Items.

## Updates

The app checks GitHub's Releases API **once a day** for a newer version tag.
When one exists, a blue notice appears at the top of the panel — *"Version
vX.Y.Z is available — click to download"* — and clicking it opens the
latest-release page. Updating is manual:

1. Download the new `.dmg` from the release.
2. Install it over the existing app (open the `.dmg`, drag to Applications).
   Settings are stored in `UserDefaults` and survive the update.
3. Remember the unsigned-build step above for the fresh download.

The check fails silently (offline, rate limit, private repo — while the
repository is private the API returns 404, so the notice effectively
activates once the repo is public). For manual end-to-end testing the
endpoint can be overridden with the `CLAUDEMETER_RELEASES_API` environment
variable.

### Releasing a new version (maintainers)

```sh
# 1. bump the version in Resources/Info.plist:
#    CFBundleShortVersionString → X.Y.Z
# 2. commit, then tag and push:
git tag vX.Y.Z && git push origin main vX.Y.Z
```

The tag push triggers CI, which builds the `.dmg` and publishes a GitHub
Release with it attached. Running apps show the update notice on their next
daily check.

## Uninstall

First remove the status line from the panel's settings — this restores your
previous status line; otherwise `~/.claude/settings.json` keeps pointing at
the deleted app. Then quit from the panel, delete `ClaudeMeter.app`, and
optionally remove `~/Library/Application Support/ClaudeMeter` (usage data and
the settings backup),
`~/Library/Preferences/com.kadiraydinli.claudemeter.plist` (settings) and the
login-item entry if "Launch at login" was enabled (toggle it off first, or
remove it in System Settings → General → Login Items).

## Notes

- On plans without a 5-hour session limit, Claude Code reports only the weekly
  window: the session row is hidden and the menu bar gauge tracks the weekly
  limit.
- This is an unofficial personal tool, not affiliated with or endorsed by
  Anthropic. Cost figures are estimates: they show what today's tokens would
  cost at public API list prices (as of 2026-12-26), not what a subscription
  is charged, and they only cover Claude Code sessions on this machine.

## License

[MIT](LICENSE) — provided "as is", without warranty of any kind; the authors
accept no liability for any use of this software.
