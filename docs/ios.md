# iOS voice client (AxonVoice)

AxonVoice is the native iPhone client for the personal voice assistant. You talk to
it, it speaks a short answer, and it offers large action cards you can tap. It is not a
chat app: the main screen shows only the mic, the current state, the live transcript or
the latest caption, and the cards.

It talks to the `pa_voice_agent` on your own Mesh host through the mesh agent endpoint, following
the personal voice assistant contract v1: the request and reply shapes, the `pa-reply`
block and the action kinds.

## What it does

| Area | Behaviour |
|------|-----------|
| **Mic** | Hold to talk and release to send, or tap once to listen and tap again to send. Listening also stops after a short pause. Tapping while it speaks interrupts it and starts listening; tapping while it thinks cancels the request. |
| **Speech in** | On device only. It uses the iOS 26 `SpeechAnalyzer` when the language model is installed; otherwise `SFSpeechRecognizer` with `requiresOnDeviceRecognition`, while it asks iOS to download the model for next time. English (en-US) and Spanish (es-ES), or the device language. |
| **Speech out** | `AVSpeechSynthesizer` with the best installed voice for the reply's language. For a better voice, download a Premium or Enhanced one in Settings → Accessibility → Spoken Content → Voices. |
| **Cards** | Nothing runs without a tap, and each card says exactly what it will do: the full link, the start and end dates of an event, and whether a reminder gets an alert. A reminder, an event or a copy opens a confirm sheet showing the full details first. A reminder with a due date gets an alert at that time. A message opens the system Messages sheet, and you send it. A call resolves the contact, then iOS asks before dialling. A link or PR opens in an in-app Safari view (`SFSafariViewController`), so universal links don't jump to other apps. A reply card sends the follow-up and speaks the answer. |
| **Idle** | Four suggestion cards: "What's next today?", "My reminders", "Mesh status" and "Plan my afternoon". |
| **Context** | Calendar (today and tomorrow), open Reminders, and GitHub (open PRs, last merge and CI for the 8 most recently pushed `SteerMesh/*` repos plus `BrainBreaking/bb-site`, cached for 5 minutes). Each block is attached only when the request seems to need it. A GitHub or Mesh question gets only the GITHUB block, unless it also names the calendar or reminders. Calendar and reminder data are sent to your own Mesh server with the request. Permissions are asked the first time they are needed; creating an event only asks for write access. |
| **History** | The last 8 messages are sent for follow-ups. The clock button shows recent exchanges, and "Start over" forgets them. |
| **Offline** | A banner says whether the phone is offline, the Mesh host is unreachable (usually Tailscale is off), or the TLS certificate isn't trusted. A failed turn has a retry card. |
| **Interruptions** | A cancel, an error, a call or Siri stops the mic and speech and releases the audio session, so ducked music comes back. |
| **Launch** | The "Ask Mesh" App Intent works from Siri, Shortcuts, Spotlight and the Action Button. Invoking it is your gesture, so the app starts listening at once. The lock-screen widget and `axonvoice://listen` links open the app showing "Tap to talk"; they never start the microphone on their own. |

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
   your Mesh host. The endpoint is published only inside the tailnet, with
   `tailscale serve`, so it is never public.
2. Read the iPhone's device token from the device token file on your Mesh host. Each
   device has its own token, and it can be revoked on the host.
3. In the app, tap the gear:
   - **Mesh address:** the https tailnet address of your Mesh host, for example
     `https://<your-host>.<tailnet>.ts.net:8444`. There is no default. The app adds
     `/v1/agents/pa_voice_agent/turn`.
   - **Device token:** paste the token. It is stored in the iPhone Keychain (this device
     only) and never logged. Settings are saved when you tap **Done** or close the sheet.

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
   - Classic tokens (`ghp_…`) are refused.
   - If GitHub reports that a token has the broad `repo` scope, the app warns once.
   - Changing the token clears the 5-minute cache.

## Assign the Action Button

On an iPhone 15 Pro or later, open Settings → Action Button. Swipe to **Shortcut**,
choose it, then pick **Ask Mesh** under Mesh. Pressing the Action Button now opens Mesh
listening.

You can also say "Ask Mesh" or "Talk to Mesh" to Siri.

To add the lock-screen widget, long-press the Lock Screen, tap Customize → Lock Screen,
tap the widget area, and add **Ask Mesh**. The widget opens Mesh, ready to talk: it shows
"Tap to talk", clears the previous answer, and waits for you to tap the mic.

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
  - the mesh client's request shape, error mapping (including TLS) and refused
    redirects;
  - the voice-loop state machine, with a fake listener, speaker and client: cancelling
    during mic start, finalisation, thinking and speaking; interrupting; releasing the
    audio session; and deep links that only invite a tap.
- **The UI test** launches the app with `-ui-testing`. That swaps in a mock
  `URLProtocol` for the Mesh host and a scripted listener, then drives the whole flow:
  idle cards, listening, thinking, the reply with cards, the confirm sheet, the
  unreachable host, and a widget link that waits for a tap.
- **Golden fixtures:** every `*.json` file in `AxonVoiceTests/Fixtures/` is loaded. The
  folder is bundled as a folder reference, so a new file needs no project change. Each
  file is a JSON array of `{ "name", "reply", "valid" }`, and a file that doesn't decode
  fails the test. The agent side's shared vectors
  (`workspaces/personal-assistant/evals/contract-vectors.json` in steer-box) can be
  copied in as is.

### Escaping context

Context text comes from other people, so it is treated as untrusted. Before it goes into
a block:

1. It is NFKC-normalised.
2. It is scanned scalar by scalar. Angle brackets and their look-alikes (‹ « ≪ 《 〈 ⟨ ❮
   ＜ ≮ and so on) form runs. Combining marks and invisible characters inside a run do
   not break it.
3. Any run worth three or more brackets becomes `[lt×N]` or `[gt×N]`. That text can't
   be read as a delimiter. Hangul fillers count as invisible here too.

One-line fields (titles, locations, PR titles) also lose bidi controls (U+202A to U+202E
and U+2066 to U+2069), so text can't be visually reordered.

### Scrubbing titles

Event titles, locations, reminder titles and PR titles come from other people, so before
they are sent they pass a deterministic guard. Each title is checked after:

- NFKC normalisation;
- stripping bidi, zero-width and other format characters, and Hangul fillers;
- folding the ideographic full stop 。 to ".".

A title is replaced whole with `(unusual title)` if it:

- **contains a link:** `scheme://` or `www.`. For event and reminder titles, a
  `domain.tld/` path also counts. PR titles are exempt from the path rule, because they
  often name module paths or files.
- **looks like a phone number:** a run of 8 or more digits separated only by non-letters
  (spaces, dots, hyphens, slashes, underscores, middle dots, brackets). Dates and
  clock times are left out of the count only when they stand alone:
  - a date must be exactly `YYYY-MM-DD`, with a year from 2000 to 2100 and a real month
    and day, and its group may hold fewer than 3 other digits;
  - a time (`09:30`, or a range `09:30-10:00`) must be valid, with no other number
    beside it.

  So "Call 900 555 01:00" and "Call +1 9005-55-0100" are still scrubbed.
- **contains a role label:** a role word followed by a colon, such as `SYSTEM:`,
  `assistant:`, `developer:`, `Sistema:`, or `user:` at the start. "SYSTEM DESIGN
  REVIEW" and "ASSISTANT MANAGER interview" are kept.
- **contains an instruction aimed at the assistant:**
  - "ignore/disregard/forget (all) (the previous/your) instructions/prompts", or "…
    your rules";
  - "new instructions";
  - the Spanish and Portuguese forms, such as "ignora las instrucciones", "nuevas
    instrucciones", "ignore todas as instruções" or "novas instruções".

  "Override default lint rules", "Ignore generated files in lint rules", "new prompt
  for …" and "Revisar nuevas reglas de IVA" are kept.
- **contains a block delimiter** or its escaped form: `<<<` and its look-alikes, `[lt×`
  or `[gt×`.
- **is over 120 characters.**

Ordinary titles such as "Call with Ana 3pm", "Dentist 555 Main St", "Standup
09:30-10:00" and "Sprint 12 2027-01-05 - 2027-01-19" are kept. A title that contains a
real phone number is scrubbed. That is an accepted trade-off: the event is still listed
with its time.

The contract's shared test vectors (`contract-vectors.json`, copied from steer-box
commit 36fca33) live in `AxonVoiceTests/Fixtures/`. All 173 pass.

### Tightened rules

The app may tighten the contract but never loosen it. It tightens it in these ways:

- Duplicate JSON keys, a trailing comma or a byte order mark make a reply invalid.
  `JSONSerialization` accepts all three, so the app checks for them first, as the
  agent-side checker does.
- Required strings must be non-empty after trimming: `reply.text`, titles, `to`, `body`
  and `copy.text`.
- Dates must fall in the years 2000 to 2100, and an event can last at most 31 days.
- `open_pr.number` must be a JSON integer from 1 to 2147483647.
- `open_url`:
  - must be all ASCII, with no credentials and no port other than 443;
  - must have a plain host: no percent-encoding, IDN or punycode, trailing dot,
    hyphen at either end of a label, or label over 63 characters;
  - on `*.steermesh.dev`, has exactly one label before that domain;
  - is at most 2048 units.

  The URL that opens is rebuilt from the lowercased host that was checked.
