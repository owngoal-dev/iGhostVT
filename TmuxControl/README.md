# iOS tmux control mode

Run `tmux -CC attach` in an iGhostVT tab, or `tmux -CC new-session`
to start a session. It works over the tab's existing connection, including
an SSH shell. The tmux windows appear in a strip above their native split
panes. Select a pane to give it the keyboard. Eject detaches the control
client and returns to the shell.

The Rust parser in `src/tmux_cc` comes from WezTerm, pinned in the
[license notice](../Licenses/wezterm/notice.json). The app builds the
static archive for its iOS platform and architecture. Install Rust 1.88 or newer with
Cargo and add `aarch64-apple-ios` for devices, `aarch64-apple-ios-sim`
for Apple Silicon simulators, or `x86_64-apple-ios` for Intel simulators.

Run the Rust and Swift bridge tests with `make tmux-control-test`.
Run `make tmux-control-live-test` to start a private tmux server, send input
through a real control client, and check the decoded output and screen capture.
