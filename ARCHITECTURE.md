# Architecture

Notchivity is a single macOS 14+ process that lives in the notch and shows coding-subscription usage, token spend and open pull requests. It has no server or database: it polls local files, local CLIs and a few HTTP APIs, diffs each reading against the last, and turns the changes into peeks and notifications.

Behaviour is described in [README.md](README.md), product intent in [PRODUCT.md](PRODUCT.md) and visual rules in [DESIGN.md](DESIGN.md).

## Topology

```mermaid
flowchart LR
    subgraph app["Notchivity app"]
        ui["Notch panels and Settings"]
        model["AppModel"]
        notifier["Notifier"]
    end
    subgraph kit["NotchivityKit"]
        usage["UsageReader"]
        spend["SpendReader"]
        prs["PRFetcher"]
        diff["EventDiff"]
        slack["SlackNudger"]
        setup["SetupDoctor"]
    end

    ui <-->|"state and actions"| model
    model -->|"old and new readings"| diff
    diff -->|"events"| model
    model -->|"notifying events"| notifier
    model --> usage
    model --> spend
    model --> prs
    model -->|"review ask"| slack
    model -->|"checklist"| setup

    usage -->|"OAuth usage API"| anthropic["Anthropic"]
    usage -->|"token via security tool"| keychain[("Keychain")]
    usage -->|"Codex and Grok logs"| logs[("Local tool logs")]
    usage -->|"agy usage"| agy["Antigravity CLI"]
    usage -->|"instead of local accounts"| proxy["CLI proxy"]
    spend -->|"session logs"| logs
    prs -->|"gh api"| github["GitHub"]
    slack -->|"chat.postMessage"| slackapi["Slack"]
    slack -->|"without a bot token: claude -p"| claude["Claude Code"]
    claude -->|"Slack MCP"| slackapi
    notifier --> center["Notification Center"]
```

| Part | Job | Where |
|---|---|---|
| Notch panels | A borderless panel on each notched screen (the first screen if none has a notch), or on every screen with external displays on: hover, keyboard, the ⌃⌥N hot key | [NotchWindowController.swift](Sources/Notchivity/NotchWindowController.swift) |
| AppModel | Owns all live state, the poll timers and the peek queue | [AppModel.swift](Sources/Notchivity/AppModel.swift) |
| UsageReader | Merges every usage source into one list of accounts | [UsageReader.swift](Sources/NotchivityKit/UsageReader.swift) |
| SpendReader | Prices this week's tokens from session logs | [Spend.swift](Sources/NotchivityKit/Spend.swift) |
| PRFetcher | Lists your open PRs and checks whether departed ones merged | [PRFetcher.swift](Sources/NotchivityKit/PRFetcher.swift) |
| EventDiff | Turns two readings into events | [Event.swift](Sources/NotchivityKit/Event.swift) |
| SlackNudger | Posts review asks and remembers their threads | [SlackNudger.swift](Sources/NotchivityKit/SlackNudger.swift) |
| SetupDoctor | The setup checklist, shared by the panel and `--doctor` | [SetupCheck.swift](Sources/NotchivityKit/SetupCheck.swift) |

State on disk:

| Store | Holds |
|---|---|
| UserDefaults | Preferences and one-time flags (setup passed, hints used) |
| `~/.config/notchivity/config.json` | Slack channel and bot token, CLI proxy URL |
| `~/.config/notchivity/slack-threads.json` | Thread to reply in, per channel and PR |
| Keychain | CLI proxy token. Claude tokens are Claude Code's own items, only read |

## Main flow

```mermaid
sequenceDiagram
    participant S as "Sources"
    participant K as "Readers"
    participant M as "AppModel"
    participant D as "EventDiff"
    participant N as "Notch and Notification Center"

    loop "PRs and spend every 60 s, usage every interval (default 180 s)"
        M->>K: "fetch"
        K->>S: "read files, run CLIs, call APIs"
        S-->>K: "raw readings"
        K-->>M: "accounts, PRs or spend"
        M->>D: "previous and new reading"
        D-->>M: "events"
        M->>N: "queue peeks, post notifications"
        M->>N: "publish new state"
    end
```

The first reading after launch is only a baseline and raises no change events. More than two events at once collapse into one summary.

## Notch states

```mermaid
stateDiagram-v2
    state "collapsed" as C
    state "peek" as P
    state "expanded" as E
    [*] --> C
    C --> P: "event queued"
    P --> C: "duration elapsed, or peek with a link clicked"
    C --> E: "hover, or a keyboard-path open"
    P --> E: "hover (600 ms or more), ⌃⌥N, or peek without a link clicked"
    E --> C: "hover out, Esc, ⌃⌥N, or keyboard lost with pointer outside"
    E --> P: "closed with a peek pending"
```

A keyboard-path open is ⌃⌥N, the collapsed notch's accessibility action, "show" in Settings, the welcome peek, or a clicked notification with no link that is not a fault. A panel opened that way ignores hover-out. A peek's timer starts only once it is on screen.

## Boundaries and constraints

- **`NotchivityKit` has no AppKit.** UI code belongs in the `Notchivity` target; the tests cover only the kit.
- **`main.swift` stays synchronous.** A top-level `await` makes it an async task, and once `app.run()` blocks inside it no other main-actor task runs.
- **A source returns nothing when its tool is absent**, so only providers in use appear. A failed poll keeps the last reading and attaches the error.
- **Account ids must stay stable.** Previous readings, custom names and alerts are matched by id.
- **Usage does not poll faster than its interval on hover.** Transient failures get a capped one-minute retry, never while any account is rate limited. A Keychain refusal is not transient, because retrying raises the macOS prompt again.
- **Run external commands through `Shell.run`** and find them with `Shell.which`: an app launched from Finder has a bare `PATH`.
- **Notifications need the `.app` bundle.** The bare SwiftPM binary has no bundle identifier and `UNUserNotificationCenter` would crash.
- **The panel takes key focus only when opened by keyboard**, so clicking the notch never pulls typing from the frontmost app.
- **The CLI proxy URL must be HTTPS unless the host is local**, and redirects are refused. Plain HTTP elsewhere is blocked by macOS and would expose the bearer token.
- **Save `config.json` through `Config.loadForUpdate`.** It throws on a file it cannot decode instead of overwriting the settings in it. The directory is owner-only because it holds the Slack token.

## Key decisions

| Chosen | Over | Why |
|---|---|---|
| One app for notch, usage and PRs | Separate notch, usage and PR tools | One app owns the notch and one poller talks to each source |
| `gh` CLI for GitHub | Calling the API with its own token | Sign-in and corporate proxy stay `gh`'s job |
| Codex and Grok usage from their logs | Calling their APIs | No credentials read and no second API caller; the cost is that readings only move when the tool runs, so they carry their age |
| `agy usage --json` for Antigravity | Reading its sign-in | The sign-in stays with `agy` |
| An elapsed Codex window reads 0%, an elapsed Grok one unknown | One rule for both | Grok's allowance is shared with other products, so an old snapshot cannot prove it is empty |
| A configured CLI proxy replaces local Claude, Codex and Grok discovery, with no fallback | Falling back when it fails | It can serve accounts with no local sign-in ([#5](https://github.com/wezzcoetzee/notchivity/pull/5)). Antigravity stays local because the proxy cannot serve it |
| Carbon `RegisterEventHotKey` | An `NSEvent` global monitor | Needs no Accessibility permission |
| Spend read incrementally from byte offsets | Rescanning the logs | A week of logs runs to gigabytes |
