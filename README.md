# Mesh Axon

Mesh Axon securely connects mobile devices to Mesh-managed agent sessions. The
default remote entry point is `mesh chat`; raw terminal sessions are an explicit
diagnostic option. The host-side Axon Agent owns PTYs, Axon Relay forwards opaque
end-to-end encrypted frames, and the Axon web client provides a mobile-first
terminal and prompt composer.

## Status

Axon is under active development. The local PTY and protocol foundations are
usable, and the relay-to-PWA MVP is implemented. Remote and mobile surfaces
remain pre-release; see `docs/IMPLEMENTATION_STATUS.md` for the production
hardening backlog.

## Components

| Component  | Location          | Purpose                                      |
|------------|-------------------|----------------------------------------------|
| Agent      | `cmd/mesh-axon`   | Own sessions and expose the local IPC socket |
| Relay      | `cmd/axon-relay`  | Route opaque encrypted frames                |
| Web client | `web/`            | Mobile PWA terminal and prompt composer      |
| iOS client | `ios/`            | Native iPhone voice client (AxonVoice)       |
| Protocol   | `pkg/protocol/`   | Versioned wire messages                      |

## Development

```bash
make test
make build
```

Start the local agent:

```bash
./bin/mesh-axon serve
./bin/mesh-axon run --name demo
./bin/mesh-axon sessions
```

The default command starts `mesh chat`. To request a specific runtime or open a
raw diagnostic shell:

```bash
./bin/mesh-axon run --name codex-demo mesh -- --target codex
./bin/mesh-axon run zsh --name shell-debug
```

After pairing, the web client lists every live session owned by the Axon Agent.
Select a session to attach to its retained output and continue interacting with
its process. The initial retained output is followed by encrypted server-pushed
terminal events without replay polling. The **New Mesh chat** form discovers
installed Mesh workspaces and offers the runtimes supported by
`mesh chat --target`.

Axon cannot adopt an arbitrary process started in another terminal because it
does not own that process's PTY. Start the process through Axon, or use the
explicit `tmux-attach` target for an independently persistent terminal session.

## iOS voice client

`ios/` holds AxonVoice, a native SwiftUI iPhone app for the personal voice
assistant. It is voice-first: hold or tap the mic, hear a short answer, and tap
the action cards it offers. It calls the `pa_voice_agent` on the mesh agent endpoint
over Tailscale and uses only system frameworks. To install it and connect it, see
`docs/ios.md`.

## Security

Axon is not approved for employer-managed machines unless the employer's
security team has explicitly authorized its use. Report vulnerabilities using
the private security-reporting flow on GitHub rather than a public issue.

## License

Mesh Axon is free to use, including commercially, under the
[SteerMesh Software License 1.0](LICENSE). Install it only from the official channels
(steermesh.dev, the SteerMesh Homebrew tap, or mesh's built-in installers). The source code is
not published. Version v0.1.1 was released under Apache-2.0.
Third-party components are listed in `THIRD_PARTY_NOTICES` in each release.
