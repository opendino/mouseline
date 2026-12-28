# Security

MouseLine needs the Accessibility permission to see mouse buttons and move windows. It has
no telemetry. Manual and opt-in automatic update checks contact GitHub. MouseLine downloads
release assets after approval and verifies their SHA-256 checksum and the app's pinned
release signature before installation. Update requests include no settings or gestures.
The keyboard is only observed while a gesture is being drawn, to catch Esc.

If you find a security problem, please do not open a public issue. Report it privately
through GitHub: the repository's **Security** tab → **Report a vulnerability**.
