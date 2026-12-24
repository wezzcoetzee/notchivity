# Notchivity

A macOS notch app that shows Claude, Codex, Grok Build and Antigravity usage across every signed-in account, what your Claude Code, Codex and Grok Build tokens would cost today and this week, and the status of your open pull requests. Hover the notch to expand it, or press ⌃⌥N from any app. Events (CI failed, approved, ready to merge, usage thresholds, usage resets, spend alerts) drop a short peek out of the notch and can post to Notification Center.

It replaces three earlier tools: boringNotch (the notch shell), [tokengochi](../tokengochi) (usage) and [pr-tracker](../pr-tracker) (PRs).

![Usage, spend and open PRs in the expanded notch](screenshots/framed/expanded.png)

## Install

Download the DMG from [Releases](https://github.com/wezzcoetzee/notchivity/releases) and drag Notchivity to Applications.

You need macOS 14 or later, the GitHub CLI signed in (`gh auth login`), and at least one of Claude Code, Codex, Grok Build or Antigravity signed in. On first launch macOS asks, once per Claude account, to let `security` use the "Claude Code-credentials" Keychain item (Notchivity reads it through that tool); click Always Allow. While those first checks run (with a Claude account found and the CLI proxy off), the line under the notch reads "click Always Allow", and the checklist shows an amber "click Always Allow in the macOS prompt". Then hover the notch, or press ⌃⌥N.

Fixes that run a command (open Claude Code, sign in to gh, authorize gh, open codex) open Terminal, so macOS asks once to let Notchivity control Terminal; allow it, or the command is copied for you to paste instead.

The app is not notarized, so the first launch shows "Apple could not verify Notchivity". Click Done, then open System Settings, Privacy & Security, and click Open Anyway next to Notchivity. Or clear the quarantine flag:

```sh
xattr -dr com.apple.quarantine /Applications/Notchivity.app
```

## States

| State | When | Shows |
|---|---|---|
| Collapsed | always | On a hardware notch: nothing, the shape matches the notch exactly, except "N to set up" until first-run setup passes. On other displays the black tab shows one account's usage % (the most used, unless you pick one in Displays) with a 2pt bar and the failing and needs-action PR counts (or category dots), each switchable in Displays. A PR fetch error shows a hollow amber ring in place of the indicator |
| Peek | for 3 s after an event | One line: what happened, then on which PR or account |
| Expanded | while hovered, or after ⌃⌥N | Usage and spend on the left, open PRs on the right, and a header line |

### The expanded panel

- **Header.** The left side shows the worst thing right now in its colour (usage at 100%, else "CI failed · web#318", else the fullest account at 90 to 99%, else spend at 90% or more of a limit, else a PR needing action, else the fullest account at 75 to 89%), and nothing when all is calm; click a PR there to open it, and hover it for the signed-in GitHub login. The right side shows "updated 12s ago", then "settings", with "setup" before it while the checklist needs a look (not once it reads "setup done"). When a fetch fails, the fault takes the freshness text's place: a lone one by name with its own fix ("Work token expired · open Claude Code"), several as a count ("2 issues · fix", which opens the setup checklist), and "offline" when two or more sources fail and all are unreachable. A PR fault shows no fix link here because the PR column carries it, and a lone fault with no fix shows no link at all (its tooltip explains). A lone fault gives up its subject (the account name) before its reason, and its tooltip has the full text; at hardware-notch width the subject usually drops ("token expired · open Claude Code"). R and Refresh Now show "refreshing…" there while fetching. Both sides stay clear of the hardware notch.
- **Usage.** One block per account, most urgent first (90%+ fullest first, then 75%+, then failing). The name and lead %, the lead window's bar with the other windows as thin lines under it, then the next reset and the other readings ("resets 2h 14m · week 61%"; a week or month lead reads "week resets Sun 13:45", at your system's 12/24h setting). The session leads unless another window has reached 75% and is fuller (the longer window wins a tie). At 75% or more the reset moves up beside the name ("Work · resets 47m") when it fits. Two accounts with one name read "1 of 2", "2 of 2". An account with no reading shows no bar, just "?" and why. Readings over 15 minutes old grey out and say "as of 3h ago".
- **Spend.** Under usage: what today's and this week's Claude Code, Codex and Grok Build tokens would cost at API list prices ("today $48.20 · week $182.40"), then one bar per day from Monday. It reads "loading…" until the first read. With a daily limit set, a dashed line marks it, past days over it are grey up to the line and lighter above it, and today's bar and figure turn amber at 75% and red at 90%; the week figure does the same against the weekly limit, with a thin bar under the week figure. Hover a figure for "N% of the $X daily limit". The line under the bars names the limits ("1.17B tokens · limit $60/day · $400/week"). Hover a bar for that day's cost and tokens.
- **PRs.** Grouped failing → needs action → ready → awaiting review. A row shows its two most urgent flags on the right and counts the rest ("+3"); the tooltip lists them all. An amber row always leads with its reason ("2 unresolved", "changes requested", "not approved", or "draft" on an approved draft), and a blue row with "awaiting review" unless it is a draft or already approved. An unreviewed draft with no CI running gets a Standby Grey dot instead of blue, in the list and on the tab. A long list ends in "view all" (or scrolls, per settings); "view all" shows up to 12 rows, then scrolls.
- **Faults carry their fix where you read them.** "token expired · open Claude Code" under the account (hover for the full sentence; an unreadable Codex or Grok reading offers "open codex" / "open grok", an Antigravity one "open agy", as does a Grok allowance period that has ended: "period ended"; after the click the link reads "waiting for codex…" and usage is re-read every 10 seconds for up to a minute). Fault sentences join their parts with " · ", and a keychain refusal reads "keychain access not allowed"; CLI proxy faults read "CLI proxy rejected the token", "CLI proxy error 502" or "CLI proxy unreachable", "GitHub unreachable · retry" (or "GitHub timed out · retry") in place of an empty PR list, or "as of 14m ago · retry" beside the PR count when the old list is still on screen. The header's "fix" opens the setup checklist with every fault's fix in one place.

### Pointer

Click a PR row to open it. Right-click a row for Open on GitHub, Copy URL and, with Slack set up, Ask for Review in Slack (hidden while an ask is posting) and Select to Ask for Review (without it, Set Up Ask for Review…, which opens Slack settings). Cmd-click rows (or Select) to pick several (a selected row's dot gets a white ring), then "ask for review in Slack" under the list sends them as one message. While an ask is posting, a "cancel" link on that line (or Esc) stops it and keeps the selection. A success shows above that line for a few seconds. A failure stays until a retry, "clear" or the next close (even one that lands after the panel closed), with a fix link when there is one ("Slack token rejected · open Slack settings", or "invite the Slack bot to the channel · open Slack", which opens the channel, as does "Slack post timed out · open Slack", so you can check before retrying; the link goes through `https://slack.com/app_redirect?channel=<id>`), and the failed PRs stay selected so the line below is the retry. The failure text is dim. When the panel has closed by then, a success is a dim "asked for review" peek with the PR refs as its detail ("N PRs" past 3) and a failure an amber one with a hollow ring. Hovering a row shows its full title and these gestures.

Right-click anywhere else for Refresh Now, Dismiss Peek (while one is up), Setup Check, Settings and Quit. Setup Check opens the checklist right away, even on a collapsed or peeking notch.

Until you've used them, hovers show one grey line under the list naming the ways in a hover never reveals: cmd-click, right-click and ⌃⌥N. Each is taught for its own 20 opens and disappears once used.

### Keyboard

⌃⌥N (switchable in Displays) opens the panel on the screen under the pointer and gives it the keyboard, focused on the PR the header names, else the first. A grey line under the list shows the keys that apply at that moment. With several displays, closing one panel resets selection and focus only when no other panel is open.

| Key | Does |
|---|---|
| ↑ ↓ Home End Page Up Page Down | Move between PRs, to the first or last, or a list's worth at a time (the focused row gets a white left edge). With no row focused, ↓ goes to the first, ↑ and End to the last, and Page Down a page in |
| Return | Open the PR in the background; the header confirms "opened web#318" and the panel stays up (a double-click or repeated open opens a PR once; a fault takes the confirmation's place) |
| Space | Select the PR for a Slack ask |
| A | Ask for review of the selection, or the highlighted PR, after a 3-second "undo" window |
| M | Open the highlighted PR's menu (the same as right-click), at that row |
| F | Apply a failed ask's fix first, else what the header link does: apply the fix when there is one fault, otherwise open the setup checklist |
| R | Refresh |
| S | Open the setup checklist (there, ↑↓ move, Return applies a row's fix, S skips it, or closes it once setup has passed, P shows or hides passed checks, Esc closes the panel) |
| V | "view all" or "show less" (only when overflow is "view all") |
| C | Clear the selection |
| ⌘, | Settings |
| Esc | Cancel a pending or posting ask, otherwise close (closing any other way cancels the ask with an "ask for review cancelled" peek) |

Letters ignore ⌘, ⌃ and ⌥ chords (except ⌘,), and holding a key does not repeat it. A key with nothing to do does not beep; when a row key cannot act, the header shows why and VoiceOver says it. During a keyboard session the pointer leaving the focused row keeps the focus. Clicking another app hands the keyboard back. If another app already owns ⌃⌥N, Settings › Displays says so and the hints stop teaching it; the app retries the shortcut when it next activates. VoiceOver announces the panel opening from the keyboard (the checklist's headline while it is up, else the worst item and any fault, else "all clear", then the PR count and the row focus lands on), the row the keys land on, peeks (headline and detail), a pending ask, its result, and faults appearing or clearing while the panel is open. PR rows carry Ask for Review and Select as actions, account rows their fix, and the collapsed hardware notch is an element of its own.

### Peeks

Click a peek to open what it is about: a PR peek opens the PR, any other opens the panel, and a failing-fetch peek opens the setup checklist with its fix. Clicking a notification opens its PR; a fault notification opens the setup checklist, and any other opens the panel. Hovering a peek waits 600 ms before expanding so the click lands first. Headlines say what happened first, then on what ("CI failed · web#318", "session at 88% · Work"), so a long ref is what gets cut, in the middle, keeping its #number. Three or more events at once (after sleep, a CI storm) arrive as one peek led by the most urgent ("CI failed · web#322 · 3 more"), with the rest counted by kind underneath ("approved · new comments · merged"); the "3 more" is dim and never truncates, so a long ref gives way instead. A peek you hover into counts as seen and does not replay. The first time setup ever passes, one peek says the notch is live ("ready · hover the notch or ⌃⌥N"); when optional checks are still off it names them ("launch at login and 2 more optional · click for setup"), and clicking it opens the checklist. While the panel is open, peeks for changes are dropped, since the rows show them; ask results, faults and the welcome still play, and notifications are unaffected.

A transient failure (expired token, network, server error) retries after a minute instead of the full refresh interval; rate limits, keychain prompts and missing Grok/Codex snapshots wait the interval.

## Settings

"settings" in the expanded header, ⌘, from the keyboard, or the right-click menu opens a standard Settings window.

| Tab | Settings |
|---|---|
| General | Launch at login (needs the app in /Applications, said in amber; "could not change login item" shows briefly if macOS refuses), the Setup check row with the checklist's own headline ("N to set up", "N to fix", "setup done", or "setup done · 2 optional off") and "show" (it always shows the headline, "running checks…" before the first checks finish), version, quit |
| PRs | Category order (drag, ⌥←/⌥→ on a focused chip, or right-click a chip for Move Left / Move Right), overflow mode (view all or scroll), rows before overflow, hide drafts, show age, and the Slack channel and bot token under "Ask for review in Slack", with a note under them saying how an ask posts ("posts through Claude Code · then ⌘-click PRs, or right-click one", "bot token · …", or an amber warning) (saved as you type, on Return, focus loss, tab switch, window close or quit; a saved channel that is not an ID shows a "not a channel ID" hint) |
| Usage | Quota source (accounts on this Mac or CLI proxy), refresh interval, "Notify when usage crosses" thresholds (an added percentage commits on Return or focus loss), "Notify when spend crosses" percentages (disabled until a daily or weekly limit is set) with daily and weekly spend limits (whole dollars; ",", "_" and spaces are ignored), account names |
| Notifications | Peek on or off, peek duration, a Permission row while macOS has not allowed notifications ("not allowed yet · allow notifications" or "denied · open System Settings") and when the app is outside /Applications, per-event Notification Center toggles grouped under "PRs", "Usage and spend" and "Faults" ("Usage alert", "Spend alert", …), disabled until notifications are allowed |
| Displays | Hover delay, the ⌃⌥N shortcut on or off, show on external displays (a black tab at the top centre of notch-less screens), what the tab shows (usage on or off and for which account, PR indicator as counts, dots or nothing; up to 8 dots, past 8 it shows 7 plus a dim "+N") |

Cmd-1 to Cmd-5 switch tabs; Cmd-W closes the window. Each tab sizes the window to its rows, capped near 80% of the screen with a hairline when it scrolls.

Slack settings and the CLI proxy URL are written to `~/.config/notchivity/config.json`. The CLI proxy token is stored in macOS Keychain; other preferences live in UserDefaults.

### CLI proxy

In Settings › Usage › Quota source › Configure, enter your [CLI proxy](https://github.com/WebDotNext/cliproxy) base URL and its read-only `USAGE_LIMITS_TOKEN`. The proxy must include [usage-limits support](https://github.com/WebDotNext/cliproxy/pull/10), have management enabled, and permit remote management when Notchivity runs on another machine. Set `USAGE_LIMITS_TOKEN` in the proxy process environment and restart the proxy to enable the scoped token. The URL must be HTTPS; plain HTTP is accepted only for localhost, an IP address or a `.local` name, which are the hosts macOS lets the app reach without TLS.

When a URL is configured, Notchivity reads `GET /v8/management/usage-limits` instead of discovering local Claude, Codex, or Grok accounts. It shows each supported account separately, maps the proxy's `xai` provider to Grok Build, and preserves unknown percentages and reset times. The proxy cannot serve Antigravity, so that is still read on this Mac and shown beside the proxy's accounts. The proxy omits account names; use the Names rows in Usage to give accounts friendly labels. The regular refresh interval still applies, so the first read can show a pending account until the proxy's background refresh completes.

Failed requests retain the last readings with an error; pending and stale observations stay marked until refreshed. Passed reset times do not invent zero usage. An empty successful response removes old accounts. Clearing the URL and saving restores local discovery and removes the stored proxy token. A configured but unreachable or invalid proxy never falls back to local discovery. Setup check and `--doctor` use the selected source too.

## Setup check

On launch the app runs a checklist: Claude sign-in found (optional once any Codex, Grok Build or Antigravity sign-in is found, so a Codex-only or Grok-only setup completes; with none read yet, the Codex and Grok rows are required and lead the list with "open codex" / "open grok"; without Claude Code installed the row reads "Claude Code not installed" with "get Claude Code"), usage readable per account, Codex and Grok Build usage when signed in, Antigravity usage when `agy` is installed, `gh` installed ("GitHub CLI not installed" with "install gh" through Homebrew, or "get gh") and signed in, PR fetch works, plus optional notifications, Slack and launch at login. Denied notifications read as off, not a warning, and a Slack channel that is not an ID warns "not a channel ID" with a fix that opens Slack settings; a working one reads "set up · posts through Claude Code" or "set up · bot token", and with no bot token and Claude Code not installed it warns "needs a bot token · Claude Code not installed". "open Slack settings" focuses the channel field when it is empty or not an ID, else the bot token. Outside /Applications, launch at login reads "optional · off · needs Notchivity in /Applications" and notifications "optional · unavailable · needs Notchivity in /Applications". After "open codex" or "open grok" the link reads "waiting for codex…" (for up to a minute) and usage is re-read every 10 seconds, on the checklist or the dashboard. Move to /Applications reads "copying…" while it copies. Until every required item has passed once, hovering the notch shows the checklist instead of the dashboard (reading "running checks…" until the first checks finish, never when its failures were skipped) and the collapsed notch reads "N to set up"; once passed, which is remembered across launches, a failing fetch is shown in the dashboard header ("Work token expired · open Claude Code").

Checks that need a look come first, failing ones on top; passing checks fold into one "N passed · show" line; optional ones sit under an "Optional" label with their fixes in grey until hovered or reached with the arrow keys. A `gh` fetch that times out (or has no network) warns rather than fails ("timed out · PRs load once GitHub answers"). Each failing row has a one-click fix and the list rechecks itself every 10 seconds. The checklist's "skip for now" link (or "close", once nothing required fails) always returns to the dashboard: the skip is remembered for that set of failing checks, so the checklist stays away and "N to set up" stays quiet until a check outside it fails; failures show in the dashboard header, and checks rerun every minute so it clears once fixed. Bring it back any time with "setup" in the dashboard header (shown while the headline needs a look), S from the keyboard, the right-click menu ("Setup Check") or Settings › General ("show", which opens it straight away); brought back that way it goes away when the panel collapses. Once setup has passed, the checklist heads "N to fix" and offers only "close". If setup passes while the checklist is on screen, it stays up, headed "setup done" (with "· 2 optional off" when optional checks are off), until the panel closes.

The same checks from the terminal:

```sh
.build/release/Notchivity --doctor
```

Exit code 1 when a required check fails.

## Data

- **Claude usage**: every 3 minutes by default (Settings › Usage), for `~/.claude` and each `~/.claude-*` sibling. The OAuth token is read from the Keychain item Claude Code created (first run shows one "security wants to use your confidential information stored in Claude Code-credentials" prompt per account; click Always Allow, and the setup row's "ask again" raises it once more). Token refresh belongs to Claude Code / T3 Code; a 401 means neither has run for a while.
- **Codex usage**: read from disk on the same interval. Codex records its rate limits in the rollout log of every session (`~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`), so there is no token and no second caller on OpenAI's API; `primary` is the session window and `secondary` the week. The row only appears when `~/.codex/auth.json` exists. The freshest reading is selected by its event timestamp across all sessions, including older sessions that have resumed. The reading only moves when Codex runs, so the panel says "as of Nh ago" once it is over 15 minutes old, and a window whose reset time has passed reads as empty again.
- **Grok Build usage**: read from `~/.grok/logs/unified.jsonl` on the same interval. Grok Build logs its included credit allowance after billing fetches (including `/usage`). The row appears when `~/.grok/auth.json` exists; credentials are never read and no API requests are made. The freshest timestamp wins, and the last reading survives log trimming while the app runs. Only the actual allowance window is shown: weekly or monthly, including legacy monthly credits. This is the subscription allowance, which can be shared across Grok products, rather than session token counts or API spending. Readings over 15 minutes old show "as of Nh ago". After the recorded period ends, usage becomes unknown until Grok records another snapshot; it is never assumed to be 0%, and the row says "period ended" with an "open grok" fix. If no snapshot exists, open `grok` and run `/usage` (update Grok Build if its version does not log billing snapshots). `GROK_HOME` and `GROK_AUTH_PATH` overrides are supported when present in Notchivity's launch environment. Grok checks are optional and never block setup. The log schema follows [Grok Build's billing implementation](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-shell/src/extensions/billing.rs).
- **Antigravity usage**: read by running `agy usage --json` on the same interval, whether the quota source is this Mac or the CLI proxy. It needs Antigravity CLI 1.5.22 or later, sends no prompt, and leaves the sign-in to `agy`. Antigravity gives its Gemini models and its Claude and GPT models separate 5-hour and weekly limits, so each group is its own row. Nothing shows when `agy` is not installed; signed out, the row reads "not signed in · open agy". Antigravity tokens are not counted in Spend.
- **Spend**: every 60 seconds from the local logs of three tools, summed into one total:
  - **Claude Code**: `~/.claude/projects/**/*.jsonl` and each `~/.claude-*` sibling, read once when one links to another. Each response is counted once by message and request id.
  - **Codex**: rollouts under `~/.codex/sessions`. Codex logs a session's running token total, often the same one twice, so each response counts what the total grew by, and a session resumed this week counts only this week's growth.
  - **Grok Build**: each session's `usage.json` under `~/.grok/sessions` (or `$GROK_HOME/sessions`), turn by turn. Grok's own cost is used where it logs one; models it does not sell (Claude through a proxy) log none and are priced from the table.

  Tokens are priced per model at API list prices: input, output, cache writes (1.25x input for Anthropic's 5 minutes and OpenAI's 30, 2x for Anthropic's 1 hour) and cache reads, with the higher tier past 100K prompt tokens for Haiku 5.5 and 272K for GPT Astra. A model the table does not know is priced as the newest of its family (Opus, Sonnet, Haiku, Fable, Mythos, Astra, Sol), and anything else counts its tokens at $0. On a subscription this is what the tokens would have cost, not what you are billed. The logs cannot tell accounts apart when sign-ins share a folder. Append-only logs are read from where the last read stopped, so only the first read of a week takes a few seconds. Prices live in `Spend.swift`.
- **PRs**: every 60 seconds via `gh api graphql` for `is:pr is:open author:@me`, up to 100 (the count reads "100+" at the limit). Uses your existing `gh auth`.
- Opening the panel refreshes its clock, and PRs refetch if the last fetch is more than a few seconds old. Usage never polls more often than its interval, except that a transient failure (expired token, network, server error) retries after a minute; a rate limit waits the full interval.

## Events

| Event | Peek | Notification Center by default |
|---|---|---|
| CI failed, conflicts, changes requested, approved, ready to merge (an approval that makes a PR ready shows as "ready to merge" alone, unless that notification is off) | yes | yes |
| Usage crossed a threshold (50 / 75 / 90 / 100 by default) | yes | yes |
| Spend crossed a percentage of the daily or weekly limit (75 / 100 by default, off until a limit is set) | yes | yes |
| New review comments, merged, usage reset, PR fetch failing, usage failing (one per outage per account) | yes | no |

The collapsed tab's % and bar use the chosen account's (else the most used) lead window, the same one the panel leads with: the session, unless another window has reached 75% and is fuller; for Grok Build, its allowance period.

A burst of more than 2 notifying events posts one summary notification instead of one each. Usage peeks at 90 %+ mention another account of the same provider when it has headroom. Thresholds fire once per crossing; a reset re-arms them. Nothing fires on the first fetch after launch.

## Slack

Optional. Fill in the channel (a pasted Slack channel link saves as its ID) and token under Settings › PRs › Ask for review in Slack, or create `~/.config/notchivity/config.json`:

```json
{ "slackChannel": "C0123456789", "slackBotToken": "xoxb-…" }
```

The bot token needs `chat:write`. Without `slackBotToken` it falls back to `claude -p` and your Slack MCP connection; if that fails the line reads "Slack via Claude Code failed · open Slack settings", with Claude Code's reason on hover. With no bot token and no `claude`, an ask stops with "Slack needs a bot token · open Slack settings". Offline reads "Slack unreachable" and a rate limit (including an HTTP 429) "Slack rate limited", both with no fix; a token without a needed scope reads "Slack token missing a scope · open Slack settings"; any other failure reads "Slack post failed", with Slack's raw error code on hover. Cancelling any ask reads "ask cancelled · may have posted · open Slack", since Slack may already have the message. The first ask posts the PR URL top-level; later asks post a reminder in that thread. Threads are remembered per channel, so changing the channel starts each PR afresh. A multi-select ask posts one list message, which becomes the thread for every PR in it.

## Build and run

Needs the full Xcode toolchain: the Command Line Tools lack the SwiftUI macro plugin, so `@State` fails to compile. Run `sudo xcode-select -s /Applications/Xcode.app` once, or prefix commands with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

```sh
swift build -c release
.build/release/Notchivity
```

Notification Center and launch at login need a real bundle:

```sh
./make-app.sh 0.2.0        # → dist/Notchivity.app, Notchivity-0.2.0.dmg, Notchivity-0.2.0.zip
open dist/Notchivity-0.2.0.dmg   # drag to Applications
```

The bundle is ad-hoc signed. On another Mac the first launch needs Open Anyway, as in Install.

Pull requests and pushes to `main` run the tests (and `swift format lint` when a `.swift-format` config exists) through the [shared macOS CI workflow](https://github.com/wezzcoetzee/.github/blob/main/.github/workflows/macos-ci.yml).

To publish a release, push a version tag from a commit containing `.github/workflows/release.yml`:

```sh
git tag v0.2.0
git push origin v0.2.0
```

The [shared macOS release workflow](https://github.com/wezzcoetzee/.github/blob/main/.github/workflows/macos-release.yml) runs `./make-app.sh` with the tag's version (without `v`) and attaches the DMG and ZIP to a GitHub Release with generated notes. Tags containing a hyphen, such as `v0.2.0-beta.1`, create prereleases. Signing stays ad-hoc; no Apple credentials or notarisation are involved.

`NOTCHIVITY_STATE=expanded` or `=peek` pins the panel open for screenshots; `NOTCHIVITY_SETTINGS=1` opens the Settings window at launch.

## Tests

```sh
swift test
```

Covers account discovery, Codex and Grok usage parsing, CLI proxy requests and quota normalization, snapshot freshness and expiry, setup diagnostics (including Codex-only and Grok-only setups), PR categorisation, flags and GraphQL decoding, the event diff and burst summaries, and Slack failure messages and their fixes.

## Formatting

```sh
swift format --in-place --recursive Package.swift Sources Tests scripts
swift format lint --strict --recursive Package.swift Sources Tests scripts
```

Rules live in `.swift-format` (4-space indent, 160 columns). `swift format` ships with the Swift 6 toolchain.

## Layout

```
Sources/NotchivityKit   models, fetchers, EventDiff, SlackNudger, SetupCheck (no AppKit)
Sources/Notchivity      NSPanel over the notch, SwiftUI views, AppModel, the ⌃⌥N hot key, Notifier
Tests/NotchivityKitTests
```

Design rules live in `DESIGN.md` and product context in `PRODUCT.md`.

## Screenshots

<table>
  <tr>
    <td><img src="screenshots/framed/peek.png" alt="Events drop out of the notch"></td>
    <td><img src="screenshots/framed/nudge.png" alt="Selected PRs with ask for review in Slack"></td>
  </tr>
  <tr>
    <td><img src="screenshots/framed/tab.png" alt="The collapsed tab on a display without a notch"></td>
    <td><img src="screenshots/framed/setup.png" alt="Setup checks with a fix on each failing row and the passing ones folded"></td>
  </tr>
</table>

These images render the real SwiftUI views offscreen with fixed sample data, so no real accounts or PRs appear:

```sh
swift build && .build/debug/Notchivity --screenshots screenshots
```

That writes the bare views to `screenshots/raw/` and the five App Store images (expanded, peek, nudge, tab, setup), with the headline and background at 2880×1800, to `screenshots/framed/`. Headlines live in `Screenshots.render`. Both modes set a $60 daily and $400 weekly spend limit for that run only, so the strip shows its limit line; your saved limits are untouched.

`--gallery <dir>` renders every state for design review: the default dashboard, loading, empty, errors, a stale list after a failed refresh, selection, overflow, Slack status and failure, the first-hover hint, a stress state (long, emoji, CJK and RTL text, every flag, every fault), a crowd (9 accounts, 50 PRs), the spend strip under every dashboard, the setup checklist with and without keyboard focus, the collapsed tab modes, all peeks and each Settings tab. Settings reads `~/.config/notchivity/config.json`, so point `CFFIXED_USER_HOME` at a scratch home to keep your own channel out of the images.
