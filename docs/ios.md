# iOS voice client (AxonVoice)

AxonVoice is the native iPhone client for the personal voice assistant. You talk to
it, it speaks a short answer, and it offers large action cards you can tap. It is not a
chat app: the main screen shows only the mic, the current state, the live transcript or
the latest caption, and the cards.

It talks to the `pa_voice_agent` on ar8 through the mesh agent endpoint, following
the personal voice assistant contract v1: the request and reply shapes, the `pa-reply`
block and the action kinds.

## What it does

| Area | Behaviour |
|------|-----------|
| **Mic** | Hold to talk and release to send, or tap once to listen and tap again to send. Listening also stops after a short pause. Tapping while it speaks interrupts it and starts listening; tapping while it thinks cancels the request. |
| **Speech in** | On device only. It uses the iOS 26 `SpeechAnalyzer` when the language model is installed; otherwise `SFSpeechRecognizer` with `requiresOnDeviceRecognition`, while it asks iOS to download the model for next time. English (en-US) and Spanish (es-ES), or the device language. |
| **Speech out** | `AVSpeechSynthesizer` with the best installed voice for the reply's language. For a better voice, download a Premium or Enhanced one in Settings → Accessibility → Spoken Content → Voices. |
| **Cards** | Nothing runs without a tap. A reminder or event opens a confirm sheet first. A message opens the system Messages sheet, and you send it. A call resolves the contact, then iOS asks before dialling. A link or PR opens in Safari. A reply card sends the follow-up and speaks the answer. Copy puts the text on the clipboard. |
| **Idle** | Four suggestion cards: "What's next today?", "My reminders", "Mesh status" and "Plan my afternoon". |
| **Context** | Calendar (today and tomorrow), open Reminders, and GitHub (open PRs, last merge and CI for the 8 most recently pushed `SteerMesh/*` repos plus `BrainBreaking/bb-site`, cached for 5 minutes). Each block is attached only when the request seems to need it. Permissions are asked the first time they are needed. |
| **History** | The last 8 messages are sent for follow-ups. The clock button shows recent exchanges, and "Start over" forgets them. |
| **Offline** | A banner says whether the phone is offline or the Mesh host is unreachable (usually Tailscale is off). Each turn has a retry card. |
| **Launch** | The "Ask Mesh" App Intent works from Siri, Shortcuts, Spotlight and the Action Button. A lock-screen widget opens the app straight into listening. |

The keyboard button at the top right is a fallback for when you can't speak aloud.

## Install on your iPhone

You need a Mac with Xcode 26 or later and an iPhone on iOS 26 or later.

1. Clone the repo and open the project:

   ```bash
   git clone git@github.com:SteerMesh/axon.git
   open axon/ios/AxonVoice.xcodeproj
   ```

2. In Xcode → Settings → Accounts, make sure you are signed in with the Apple ID of team
   `647LMXX4U7`. The project already uses that team with automatic signing. The bundle
   ids are `com.brainbreaking.axon.voice` and `com.brainbreaking.axon.voice.widget`.
3. Connect the iPhone by cable (or pair it over Wi-Fi in Window → Devices and
   Simulators). If asked, turn on Developer Mode on the phone: Settings → Privacy &
   Security → Developer Mode, then restart.
4. Pick the **AxonVoice** scheme and your iPhone as the destination, then press Run (⌘R).
5. The first time, trust the developer on the phone: Settings → General → VPN & Device
   Management → your developer app → Trust.

## Connect it to Mesh

1. Make sure Tailscale is installed and connected on the iPhone, in the same tailnet as
   ar8.
2. Get the device token on ar8:

   ```bash
   ssh ar8 cat ~/.config/mesh/personal-device-iphone.txt
   ```

3. In the app, tap the gear icon:
   - **Mesh address:** leave the default `https://ar8.tailcf8c04.ts.net:8444`, or paste
     another https base URL. The app adds `/v1/agents/pa_voice_agent/turn`.
   - **Device token:** paste the token and tap **Done**. It is stored in the iPhone
     Keychain (this device only) and never logged. To revoke it, remove it on ar8.

## Optional: GitHub token

Without a token, only public repos are visible, and GitHub allows 60 requests an hour.
For private repos:

1. On GitHub, go to Settings → Developer settings → Fine-grained tokens → Generate new
   token.
2. Set the **resource owner** to `SteerMesh`. A fine-grained token covers one owner, and
   the app stores one token, so `BrainBreaking/bb-site` is read with the same token; it
   is visible only if it is public or the token can reach it.
3. Under **Repository access**, choose All repositories.
4. Under **Permissions**, grant read-only access to:
   - Pull requests
   - Checks
   - Metadata (this one is always included)
5. Paste the token into the app under Settings → GitHub.

## Assign the Action Button

On an iPhone 15 Pro or later, open Settings → Action Button. Swipe to **Shortcut**,
choose it, then pick **Ask Mesh** under Mesh. Pressing the Action Button now opens Mesh
listening.

You can also say "Ask Mesh" or "Talk to Mesh" to Siri.

To add the lock-screen widget, long-press the Lock Screen, tap Customize → Lock Screen,
tap the widget area, and add **Ask Mesh**.

## Development

```bash
cd ios
xcodegen generate   # only after adding or removing files; the project is committed
xcodebuild -project AxonVoice.xcodeproj -scheme AxonVoice \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' test
```

- **Unit tests** (Swift Testing) cover:
  - the `pa-reply` validator: the fence, exact keys, UTF-16 lengths, ISO 8601 with
    offset, the URL allowlist, and `end` after `start`;
  - golden fixtures in `AxonVoiceTests/Fixtures/`;
  - the context builder, including escaping;
  - the keyword heuristics;
  - history trimming;
  - the mesh client's request shape and error mapping.
- **The UI test** launches the app with `-ui-testing`. That swaps in a mock
  `URLProtocol` for the Mesh host and a scripted listener, then drives the whole flow:
  idle cards, listening, thinking, the reply with cards, the confirm sheet and the
  unreachable host.
- **Golden fixtures:** to check against the steer-box workspace evals, drop them into
  `AxonVoiceTests/Fixtures/` as a JSON array of `{ "name", "reply", "valid" }`.

### Tightened rules

The app may tighten the contract but never loosen it. It tightens it in these ways:

- Required strings must be non-empty after trimming: `reply.text`, titles, `to`, `body`
  and `copy.text`.
- `open_pr.number` must be a positive JSON integer.
- `open_url`:
  - has no credentials;
  - uses no port other than 443;
  - is at most 2048 units;
  - if on `*.steermesh.dev`, has exactly one label before that domain.
