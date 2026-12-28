# Compose key / dead keys in the input box

StoGram accepts composed text (e.g. Compose + `;` + `e` → `ę`) from any
terminal that performs composition and delivers the result to the application.

## StoGram-side notes

- Notcurses enables the kitty keyboard protocol, including “report associated
  text”. Some terminals then send composed/IME text as a pure text event with
  an empty modifier field (`CSI 0;;<codepoint>u`), which notcurses 3.0.17's
  parser rejects. StoGram resets the kitty keyboard protocol flags after
  initialization (`CSI = 0 u`) so composed text arrives as plain UTF-8 instead.
- When a terminal does report associated text, StoGram inserts all reported
  codepoints (not only the first), so base + combining-mark compositions work.

## Ghostty on Linux/Wayland

Ghostty is a GTK4 application. On Wayland, GTK4 relies on the active input
method for Compose/dead-key handling; without a working IBus setup Ghostty
ignores Compose sequences and never sends the composed character to StoGram.

Known workaround: force GTK's simple input method module, which handles XKB
Compose itself.

Test:

```sh
GTK_IM_MODULE=simple ghostty
```

Verify inside Ghostty:

```sh
echo "$GTK_IM_MODULE"   # -> simple
```

Persist when Ghostty is launched via its systemd user service:

```sh
mkdir -p ~/.config/systemd/user/app-com.mitchellh.ghostty.service.d
cat > ~/.config/systemd/user/app-com.mitchellh.ghostty.service.d/99-compose.conf <<'EOF'
[Service]
Environment="GTK_IM_MODULE=simple"
EOF
systemctl --user daemon-reload
systemctl --user restart app-com.mitchellh.ghostty.service
```

On NixOS/home-manager:

```nix
systemd.user.services."app-com.mitchellh.ghostty".environment.GTK_IM_MODULE = "simple";
```

If Ghostty is launched from a shell or desktop entry instead, set
`GTK_IM_MODULE=simple` in that environment. Alternatives are enabling a
working IBus setup (GTK4 uses it for Compose) or launching Ghostty under X11
with `GDK_BACKEND=x11 ghostty`.

Reference: ghostty-org/ghostty discussions #9686 and #12513.
