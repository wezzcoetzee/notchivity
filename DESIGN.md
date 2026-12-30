---
name: Notchivity
description: A macOS notch instrument for coding-subscription usage and pull request status
colors:
  panel-black: "#000000"
  reading-white: "#FFFFFF"
  dimmed-grey: "#787878"
  past-bar: "#5C5C5C"
  over-bar: "#B3B3B3"
  standby-grey: "#404040"
  stroke-grey: "#333333"
  track-grey: "#212121"
  rule-grey: "#171717"
  hover-grey: "#141414"
  fault-red: "#F7524A"
  caution-amber: "#D19921"
  clear-green: "#40BA4F"
  standby-blue: "#59A6FF"
  notice-violet: "#BD8CFF"
typography:
  title:
    fontFamily: "SF Pro (system)"
    fontSize: "13px"
    fontWeight: 600
  body-strong:
    fontFamily: "SF Pro (system)"
    fontSize: "12.5px"
    fontWeight: 600
  body:
    fontFamily: "SF Pro (system)"
    fontSize: "12px"
    fontWeight: 500
  detail:
    fontFamily: "SF Pro (system)"
    fontSize: "11px"
    fontWeight: 400
  label:
    fontFamily: "SF Pro (system)"
    fontSize: "10.5px"
    fontWeight: 600
    letterSpacing: "0.4px"
rounded:
  notch-collapsed: "12px"
  notch-expanded: "22px"
  control: "5px"
  control-sm: "4px"
spacing:
  hairline: "1px"
  xs: "4px"
  sm: "8px"
  md: "12px"
  gutter: "18px"
  gap: "22px"
components:
  pr-row:
    backgroundColor: "{colors.panel-black}"
    textColor: "{colors.reading-white}"
    typography: "{typography.body-strong}"
    height: "36px"
    padding: "0 8px"
  pr-row-hover:
    backgroundColor: "{colors.hover-grey}"
  usage-ring:
    backgroundColor: "{colors.track-grey}"
    rounded: "9999px"
    height: "5px"
  usage-bar-collapsed:
    backgroundColor: "{colors.track-grey}"
    rounded: "9999px"
    height: "2px"
  link:
    textColor: "{colors.standby-blue}"
    typography: "{typography.detail}"
  section-title:
    textColor: "{colors.dimmed-grey}"
    typography: "{typography.label}"
  segmented-option:
    backgroundColor: "{colors.panel-black}"
    textColor: "{colors.dimmed-grey}"
    typography: "{typography.detail}"
    rounded: "{rounded.control}"
    padding: "3px 9px"
  segmented-option-selected:
    backgroundColor: "{colors.notice-violet}"
    textColor: "{colors.panel-black}"
  chip:
    backgroundColor: "{colors.panel-black}"
    textColor: "{colors.reading-white}"
    typography: "{typography.detail}"
    rounded: "{rounded.control}"
    padding: "4px 9px"
---

# Design System: Notchivity

## 1. Overview

**Aurora**

The collapsed panel blends into the hardware notch. On expansion, a black header clears the camera. Static rose, violet and mint gradients sit behind usage rings and spend, fading into a near-black pull request list. The rings show capacity, while icons and short labels identify PR status.

- Two motions only: the panel shape eases out over 220ms, content fades in over 100ms after a 100ms delay, landing as the shape finishes. Content vanishes instantly on collapse.

## 2. Colors: The Instrument Palette

Black panel, white readings, one grey ramp for structure, four alarm lamps and one notice lamp.

### Primary
- **Reading White** (#FFFFFF): All primary text, the collapsed usage bar fill under 75%. White is the neutral reading, not an accent.

### Neutral
- **Panel Black** (#000000): The hardware notch band and collapsed tab. Settings uses a near-black canvas.
- **Dimmed Grey** (#787878): Secondary text: section titles, sub-labels, refs, ages, unselected tabs, header meta. Settings and the expanded panel use brighter secondary text on tinted surfaces.
- **Past Bar Grey** (#5C5C5C, `Color.pastBar`): Past days' bars in the Spend Strip, at least 3:1 on black.
- **Over Bar Grey** (#B3B3B3, `Color.overBar`): a past day's overage above the daily line.
- **Standby Grey** (#404040): Status dot for a setup check that is switched off (denied notifications included), and for an unreviewed draft with no CI running.
- **Stroke Grey** (#333333): 1px outlines on fields and chips in Settings. Also the fill of a selected PR row that has keyboard or hover focus.
- **Track Grey** (#212121): Empty portion of usage bars.
- **Rule Grey** (#171717): Hairline separators between rows and above link lines.
- **Hover Grey** (#141414): Row background on hover. The only hover treatment in the notch.

### Tertiary: The Lamps
- **Fault Red** (#F7524A): Failing CI, conflicts, usage at 90% or above, a failing required setup check. In the checklist, passing and switched-off rows dim their titles so only rows that need a look stay white. With Caution Amber, the only colours that may appear in the collapsed tab as counts.
- **Caution Amber** (#D19921): Needs action (changes requested, review comments), usage 75 to 89%, the "N to set up" label, optional checks needing attention in the setup checklist. A failed fetch is not amber in the dashboard: it is counted in the header in white. The one exception is the collapsed tab, where a PR fetch error is a hollow amber ring, distinct from the filled lamps.
- **Clear Green** (#40BA4F): Ready to merge, approved, a passing setup check. Also the 5px dot meaning "nothing open, all fetched". A passing CI is the absence of an alarm and shows nothing.
- **Standby Blue** (#59A6FF): Awaiting review, as the dot and as the "awaiting review" flag. Doubles as the link colour ("view all", "close", "setup", "settings", fix buttons).
- **Notice Violet** (#BD8CFF): Informational events only (usage reset, merged, the one-time "ready" peek). Never used for PR state.

### Named Rules
**Expanded palette.** Aurora uses brighter variants of the status colours on tinted surfaces. Provider colours give way to warnings at 75% and critical readings at 90%. The hardware notch band stays solid black.

## 3. Typography

**Display Font:** none. There is no display tier.
**Body Font:** SF Pro via the system font, with monospaced digits wherever a number can change.
**Label/Mono Font:** SF Pro semibold, uppercased and tracked for section titles.

### Hierarchy
- The expanded panel uses 19pt ring readings, 22pt daily spend and 15pt weekly spend.
- Account names and the list heading use 13pt semibold. PR titles use 13.5pt medium, with 11.5pt monospaced refs and 12pt status text.
- Setup and Settings retain the compact 10.5–13pt scale, with a 19pt semibold heading for the active Settings pane.

### Named Rules
**The Steady Digit Rule.** Every percentage, count, and countdown uses monospaced digits so the layout does not shift as values tick.

## 4. Elevation

Keep surfaces flat. A fine border groups spend, a hairline separates usage from PRs, and tinted fills distinguish failed, hovered and selected rows.

## 5. Components

### Notch Shape
The signature component. A black `UnevenRoundedRectangle` with only the bottom corners rounded: 12px collapsed, 22px expanded or peeking. Width is the hardware notch when collapsed, 440px for a peek, 674px expanded, 720px for setup. Shape animates with ease-out over 220ms; content fades in over 100ms after a 100ms delay and is removed instantly on the way back.

### Collapsed Tab (screens without a notch)
- **Content:** the chosen account’s (else the most used) first available window percentage in Detail size, a 2px usage bar, and either counts (Fault Red failing, Caution Amber needs action) or up to eight 5px category dots (past eight, seven dots and a dim "+N"). In either mode a fetched, empty list shows one 5px Clear Green dot.
- **Errors:** a PR fetch error replaces the indicator with a 7px hollow Caution Amber ring (1.5px stroke), so a fault never reads as a needs-action lamp; a usage reading that failed to refresh or is over 15 minutes old shows its percentage and bar in Dimmed Grey (red stays red), and "?" once its window has reset.
- **Rule:** on a hardware notch it renders nothing. Only "N to set up" in Caution Amber may override that silence; while the first-launch checks run (a Claude account found, CLI proxy off) it reads "click Always Allow".

### PR Row
Each 36pt row has an 18pt category icon, a 100pt middle-truncated reference, a single-line title, up to two flags, an overflow count and optional age. Hover replaces the age with an open arrow. A white ring marks selection and a white leading edge marks keyboard focus. The tooltip includes the full reference, title, flags and gestures.

### Usage Rings
Show up to four accounts beside spend before scrolling horizontally. A 5pt arc surrounds the lead percentage. Account name, duplicate number and reset sit below. Hover reveals the other usage window when available. Click to pin or release it. Keep fault reasons and fixes below the rings at full width.

### Spend Strip
The 202 × 118pt panel holds daily and weekly totals above seven Monday-first bars. Hover or click a bar to inspect the day. Mint marks today unless the daily limit calls for amber or red. Keep the limit line and brighter overage segment on a shared scale. Weekly tokens and limits are available in the tooltip and VoiceOver.

### Header
Notch-height row in Detail, Dimmed Grey. The left slot, the first one seen, in Body (12 medium), carries state, not identity: the worst thing right now in its lamp colour (usage at 100%, else a failing PR "CI failed · web#318", else the fullest account at 90 to 99% "session at 96% · Claude", else spend at 90% or more of a limit, else a PR needing action, else the fullest account at 75 to 89%), and nothing when calm; a PR there opens on click, its ref truncating in the middle. The separator stays Dimmed Grey. The GitHub login is that slot's tooltip. On the right: freshness ("updated Ns ago", or "usage updated…" while PRs have never loaded), replaced for 2 seconds by a keyboard confirmation ("opened web#318", which gives way to a fault reason), or by "refreshing…" while R or Refresh Now fetches; then the faults in white: a lone fault by name with its own fix link ("Work token expired · open Claude Code"), several as a count with a "fix" link ("2 issues · fix"), "offline" when two or more sources fail and all are unreachable; a PR fault shows no fix link here, since the PR list carries it, and a lone fault with no fix shows no link (its tooltip explains); with no fault, a "setup" link only while the checklist's headline needs a look (not at "setup done"); then the Settings gear. A fault takes the freshness text's place rather than adding to it. The header shares its band with the hardware notch, so each side is capped at its half of the panel minus the notch width; the fault text truncates before the links, and a lone fault gives up its subject (the account name) before its reason, with a tooltip of the full text; at hardware-notch width the subject usually drops ("token expired · open Claude Code"). Both "fix" and "setup" open the setup checklist over the dashboard. Every link in the notch has a 24px-tall hit area around its 11px text. Every " · " in the notch is one dimmed separator with the same spacing.

### Keyboard Session
⌃⌥N opens the panel with the keyboard, focusing the PR the header names, else the first. ↑↓ step a row, Home and End jump to the ends, Page Up and Page Down move a list's worth; with no row focused, ↓ goes to the first row, ↑ and End to the last, and Page Down a page in. A double-click or repeated open opens a PR once. ⌃⌥N, if another app held it at launch, is retried when the app activates, and opening the panel refreshes the clock. Every unmodified key belongs to the panel, so none beeps. The focused row carries the white leading edge (see PR Row), and the pointer leaving it keeps the focus. Under the list, one Detail Dimmed Grey line lists the keys that do something right now ("↑↓ move · ↩ open · m menu · space select · a ask · f fix · r refresh · s setup · v view all · ⌘, settings · esc close"): entries flow and wrap, with a dim " · " only between entries on the same line. It shows for the whole keyboard session, PR keys only when there are PRs, Slack keys only with Slack set up, "c clear" only with a selection, "f fix" whenever a fault or a failed ask's fix shows, "v" only when the list overflows and overflow is "view all". The pointer never sees it. "a" waits 3 seconds on a Link line ("asking for review of 2 PRs · undo") before posting; Esc or "undo" cancels, Esc also cancels an ask that is posting, and it closes the panel only when nothing is pending. Closing any other way cancels the ask and raises a dim "ask for review cancelled" peek. Cancelling any ask reads "ask cancelled · may have posted" with "open Slack", since the message may already be sent. "m" opens the highlighted PR's menu (the same actions as its right-click) under that row's leading edge, "f" applies a failed ask's fix first, else does what the header's fault link does: applies a lone fault's fix, or opens the checklist. Fix feedback ("copied") flashes in the header. VoiceOver hears the notch's state on a keyboard open (the checklist's headline, else the worst item and fault, else "all clear"), peeks (headline and detail), a pending ask, its result, a key that cannot act and why (also flashed in the header), and faults appearing or clearing while the panel is open.

### Section Title
Label style in Dimmed Grey with 6px below. Optional count beside it, also Label style in Dimmed Grey, shown only when it is a real non-zero reading.

### Link
Standby Blue Detail text with 8px top padding and a Rule Grey hairline above. Used for "view all", "show less" and the selection line. The same blue without the hairline marks inline links ("close", setup fixes). Never underlined, never a button chrome.

### Peek
440px wide, 14px status dot in the event tone (hollow for a fault in the app's own plumbing: a failing fetch or usage, a failed ask, which is Caution Amber; a successful ask is dim, "asked for review" over its PR refs, or "N PRs" past 3), Title headline over Detail Dimmed Grey line. Sits below the notch height plus 6px. Click opens the event URL and dismisses the peek. Headlines lead with what happened, then the subject ("CI failed · web#318", "session at 88% · Work"), so truncation cuts the subject, never the news; a PR ref truncates in the middle, keeping its "#number". Three or more queued events become one peek: the most urgent headline plus "· 3 more" (the count in Dimmed Grey, never truncated, so a long ref gives way), and the rest counted by kind as the detail ("approved · new comments · merged"). The first time setup ever passes, a single Notice Violet peek says "ready · hover the notch or ⌃⌥N", with the optional checks still off named in its detail ("launch at login and 2 more optional · click for setup"); clicking it opens the checklist. While the panel is open, peeks for changes are dropped, since the rows already show them; ask results, faults and the welcome still play.

### Setup Checklist
720px wide with 43px rows. Required checks that need a look first, failing rows on top. Passing checks, required and optional, fold into one dim "N passed" row with a "show" link. Optional checks that need a look follow under one "OPTIONAL" Section Title, with the "optional ·" prefix dropped from their details and their fix links in Dimmed Grey until hovered or focused, so the required fixes lead the eye. Passing and switched-off titles dim; only rows that need a look stay white. The header, in Body, reads "N to set up" in Caution Amber with "skip for now" (or "close" once nothing required fails). Until setup has passed, hovering before the first checks finish shows it reading "running checks…", with an amber Body line "click Always Allow in the macOS prompt" during the very first run; never when its failures were skipped. After setup has passed once (remembered across launches) it reads "N to fix" (failing and warning rows) with "close" and no skip. If setup passes while it is on screen it stays up, reading "setup done" (or "setup done · 2 optional off"), until the panel closes; Settings › General uses the same headline. Move to /Applications reads "copying…" on its link while it copies. From the keyboard, ↑↓ moves the same white-edged highlight as PR rows through the rows, Return applies the row's fix (a row without one says so), S skips the checklist (as "skip for now" does; the skip is remembered per set of failing checks, and "N to set up" stays quiet until a check outside it fails), P toggles the passed fold and Esc closes the panel; "↑↓ move · ↩ fix · s skip · p passed · esc close" shows once the arrows are in use, without "↩ fix" on a row that has none.

### Settings Controls
- **Sidebar:** 174pt wide with static rose, violet and mint glows. Pair each label with a symbol and mark the selection with a translucent white fill. The 660 × 580pt window caps its height at 80% of the screen. Only the content below the pane heading scrolls.
- **Groups:** 13pt semibold headings above lightly filled, outlined groups with 10pt corners. Labels sit left, controls right. Standard rows are at least 41pt tall with fine separators.
- **Controls:** segmented options have 5pt corners and a violet selection with black text. Switches use mint.
- **Category order:** two columns in reading order, with a grip and coloured status name. Drag, use ⌥←/⌥→ or choose Move earlier / Move later.
- **Fields and chips:** 5px radius, Stroke Grey outline, 4px by 9px padding. Text fields are a chip holding right-aligned Body text; the CLI proxy sheet's full-width fields use 8px padding.
- **Menu picker:** a chip holding the current value and a Dimmed Grey up-down chevron. Used where the options come from data (which account), so a segmented control would overflow.
- **Links and status:** lowercase like the notch ("configure…", "show", "quit"). Switches, pickers and name fields write through; the Slack fields save as you type (the channel only once it looks like an ID, so a half-typed channel never switches Slack actions on; a pasted Slack channel link saves as its ID; a saved one that is not an ID turns its hint Caution Amber, "not a channel ID"; Launch at login's "needs Notchivity in /Applications" detail is Caution Amber too), and on Return, focus loss, section switch, window close or quit. There is no Save. The CLI proxy sheet is the exception: it validates and stores a Keychain token, so it keeps native Cancel and Save buttons.
- **Disabled rows:** the title dims to secondary grey with the control. With no spend limit set, the spend-alert chips dim and disable ("set a limit above to use these").
- **Threshold tokens:** percentages wrap after five columns. Return or focus loss commits a valid percentage. Each token has a remove button.

## 6. Do's and Don'ts

### Do:
- **Do** use monospaced digits for anything that ticks.
- **Do** write copy in lowercase, terse and factual: "nothing open", "resets 2h 10m".
- **Do** animate only the shape (220ms ease-out) and a delayed content fade (100ms after 100ms). Remove content instantly on collapse.
- **Do** put actions where the data is: click a row, right-click for more. Settings is the only separate surface.

### Don't:
- **Don't** build anything from boringNotch or Dynamic Island clones: no media player, no bouncy island physics, no glassy or blurred chrome.
- **Don't** show anything in the collapsed hardware notch except "N to set up". Faults after first-run setup stay silent there: they surface as one peek and the header's issue count. (Decided 2026-11-18.)
- **Don't** show usage as percent remaining. It is always percent used, and tooltips and VoiceOver say "used". (Decided 2026-11-18.)
- **Don't** repeat an event, and never peek on the first fetch after launch.
- **Don't** use exclamation marks, encouragement, or chatter in copy. No em dashes.
- **Don't** open modals inside the notch. Inline states (loading…, nothing open, error line) only.
