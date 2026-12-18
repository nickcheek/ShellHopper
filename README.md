# ShellHopper

<p align="center">
  <img src="assets/ShellHopperIcon.png" width="180" alt="ShellHopper icon">
</p>

<p align="center">
  <strong>Your servers are organized. Your terminal should be too.</strong>
</p>

ShellHopper is a native macOS terminal built for developers, administrators, and operators who manage more servers than a row of unlabeled terminal tabs can reasonably handle.

It turns your existing OpenSSH configuration into a visual workspace: group hosts by environment or purpose, connect without hunting for aliases, run commands across selected servers, and keep every result in its own clearly named session. Your normal shell, keys, agent, aliases, and `ProxyJump` configuration keep working exactly where you expect them to.

<p align="center">
  <img src="assets/ShellHopperScreenshot.png" alt="ShellHopper showing organized SSH host groups and the terminal context menu">
</p>

## Download

Download the latest signed and notarized universal DMG from [GitHub Releases](https://github.com/nickcheek/ShellHopper/releases). It supports Apple silicon and Intel Macs running macOS 13 or newer.

Open the DMG, then drag ShellHopper into Applications. No account or setup wizard is required.

## Built for server sprawl

ShellHopper is most useful when “just SSH into it” has become fifty aliases spread across development, staging, production, client environments, cloud accounts, and a home lab you definitely meant to document.

- **See the fleet before connecting.** Import `~/.ssh/config`, arrange hosts under collapsible headers, reorder them, and add separators where they help.
- **Run one task across selected servers.** Select the hosts you need, enter a command or multiline script, and run it without manually opening every connection first.
- **Keep output understandable.** Each server gets its own managed tab, and later commands reuse the correct session instead of creating tab number seventeen.
- **Build the workspace you need.** Keep servers in reorderable tabs, split any pane right or down, and nest additional splits to watch or operate several sessions at once.
- **Save the commands you actually repeat.** Shared saved commands are available from every terminal's right-click menu.
- **Stay in control.** Choosing a saved command only pastes it. ShellHopper never presses Enter for you, so you can inspect or change it before anything runs.
- **Use the SSH setup you already trust.** Keys, agents, aliases, ports, users, identity files, and jump hosts remain in OpenSSH rather than another proprietary vault.

## What makes ShellHopper different

ShellHopper is not trying to replace the shell with a dashboard or turn terminal work into a cloud service. It adds organization around the terminal while keeping the terminal itself familiar.

### Organized hosts, not memorized aliases

Your SSH hosts live in a searchable sidebar with collapsible, reorderable groups. Organize them by environment, application, customer, cloud account, or whatever matches the way you actually think about the infrastructure.

Double-click a host to open a managed SSH tab, connect the current pane from its context menu, or launch a saved host directly from the macOS menu bar.

### Copy files with SFTP

Right-click a host and choose **Open with SFTP**. Double-click a folder or paste a path into the address bar and press Return. Use Back, Up, or Home to get around. The eye button shows hidden files.

Drag files or folders to Finder to download them. Drop them into the window to upload to the current directory. You can also use the upload and download buttons. Both directions leave the originals in place. Choose **Merge** to combine matching folders and their subfolders. For each matching file, choose **Skip** or **Replace**. Files found only at the destination stay in place. If Finder assigns a new name on drop, use Download and select the parent folder to merge. Remote replacement requires the OpenSSH POSIX rename extension. Interrupted transfers may leave partial copies. Symbolic links and special files cannot be copied.

Right-click in the file list to create a folder in the current directory. Right-click a file or folder to rename or delete it. Confirming **Delete** permanently removes the remote item, including any hidden files and subfolders. There’s no Trash or undo.

SFTP remembers the last directory for each connection. If that directory is unavailable, it opens your home directory. Right-click in a connected SSH pane and choose **Open SFTP Here**. ShellHopper looks up the login shell’s directory over the pane’s SSH connection without typing into the terminal. If the server cannot report it, SFTP identifies the fallback folder. From SFTP, right-click a folder or the background and choose **Open Terminal Here** to launch a new SSH tab. These actions assume the shell and SFTP use the same filesystem paths.

- Press **⌘F** to filter the current folder or select a file and press **Space** for Quick Look.
- Choose **Edit** to open a file in your preferred Mac editor. Pick one the first time or use **Edit With…** to change it for all connections. Saves upload automatically while the SFTP window stays open. If the remote contents change, syncing pauses and Finder reveals the local copy. Working copies remain in a private temporary folder after closing. Editing requires the OpenSSH POSIX rename extension.
- Choose **Permissions…** to view or change the three octal permission digits on a file or folder.
- Open **Transfers** to follow queued copies, cancel a job, or retry it. For folders, the progress bar and time estimate track the current file. Cancelling leaves previously copied files in place.

### Multi-server work without mixed output

Select several hosts in the sidebar and send them one command or a multiline script. ShellHopper opens or reuses one managed tab per host, waits for each SSH connection to be ready, and keeps the output separated by server.

That makes routine work—checking versions, inspecting service status, reviewing disk usage, or applying the same safe change across a group—faster without sacrificing visibility.

### Tabs and split panes built for real operations

Every local or SSH session can live in its own named tab, and tabs can be reordered, renamed, reopened, or closed in groups. When you need several sessions visible together, split any terminal pane to the right or downward.

Splits are fully nestable, so one tab can hold the exact working layout you need: production beside staging, a log stream above a command shell, or several related servers visible at the same time. Each pane remains an independent terminal and can connect to a different saved host from its right-click menu.

ShellHopper restores the tab order and complete nested split layout after restarting, while restored SSH panes remain safely disconnected until you choose to reconnect them.

### Saved commands with a safety catch

Right-click any terminal and choose **Saved commands** to paste a shared command into that pane. Review it, edit it if needed, and press Enter when you are ready.

Choose **Manage saved commands…** to add, rename, reorder, or remove commands. Entries are limited to one line so a saved command cannot conceal an embedded Enter.

### A complete terminal, not a limited SSH console

- Local login shells using your real shell configuration, including Oh My Zsh.
- Tabs and recursively nested split panes that preserve independent terminal sessions.
- Truecolor, alternate screens, mouse reporting, bracketed paste, application cursor keys, and scrollback.
- Proper support for interactive tools such as `vim`, `less`, history search, and terminal mouse applications.
- Searchable terminal output and a command list for each pane. Local zsh panes start with up to 1,000 commands from your existing zsh history. Press Up at a fresh prompt to recall the most recent command, including a multiline command.
- A command editor in local zsh tabs with word selection, type-to-replace, cut, copy, and paste. SSH panes and other shells keep standard terminal input for now. Long lines wrap at the pane edge; turn that off with **ShellHopper › Settings › Word Wrap** to keep each line on one row and scroll sideways instead.
- Command-clickable URLs and local paths.

### Practical Mac integration

- Open or return to saved hosts from the menu bar.
- Drop local files onto a connected SSH pane to upload them to that server's home directory.
- Restore tab order, nested splits, host order, collapsed groups, and sidebar organization after restarting.
- Reopen the last closed tab when “I definitely meant to close that” turns out to be inaccurate.

## The basic workflow

1. Launch ShellHopper and import the usable entries from `~/.ssh/config`.
2. Arrange hosts into groups such as Development, Staging, Production, Clients, or Home Lab.
3. Double-click one host for an interactive session, or select several hosts for a shared task.
4. Enter a command or multiline script and choose **Run on selected hosts**.
5. Review each server's output in its own tab and continue working in the open sessions.

## Deliberately local

ShellHopper has no account, subscription, telemetry, cloud sync, or AI running in the app. There is no separate credential store to maintain and no service that needs to remain available before you can reach your servers.

It saves host organization, saved commands, and safe interface state here:

```text
~/Library/Application Support/ShellHopper/config.toml
```

It does **not** store passwords, terminal output, environment variables, SSH credentials, pending commands, or scrollback. Authentication remains with your SSH configuration, keys, agent, and interactive prompts.

Saved commands are plain text. They are intended for repeatable shell commands—not passwords, tokens, or other secrets. Restored SSH panes start disconnected and reconnect only when you request it or send a multi-host command to that server.

An existing TermiSlop configuration is copied into the new location on first launch, and the old file is left untouched.

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘T` | Open a local terminal |
| `⌘W` | Close the active pane or tab |
| `⌘⇧T` | Reopen the last closed tab |
| `⌘1`–`⌘8` | Switch to a numbered tab |
| `⌘9` | Switch to the last tab |
| `⌘⇧[` / `⌘⇧]` | Switch tabs |
| `⌘F` | Search terminal output |
| `⌘L` | Search, copy, or paste commands from the current session |
| `⌘K` | Clear the active terminal and scrollback |
| `⌘D` | Split the active pane right |
| `⌘⇧D` | Split the active pane down |
| `⌘A` | Select the command editor's text, or all terminal output when the editor is empty or a program is running |
| `↑` / `↓` | Step through this session's commands in the command editor |
| `⇧Enter` | Add a line to the command in the command editor |
| `Tab` | Hand the typed command to zsh for completion |
| `⌘↓` | Return to live output |
| `⇧Page Up` / `⇧Page Down` | Move through scrollback |
| `⌘` + click a URL or local path | Open it with the default macOS app |
| Shift + drag | Select text when a terminal program owns the mouse |

## Build from source

Building requires macOS, Xcode Command Line Tools with Swift, and a current stable Rust toolchain. Keep the generated `ShellHopperSFTP` helper beside the `shellhopper` executable.

```sh
git clone https://github.com/nickcheek/ShellHopper.git
cd ShellHopper
cargo build --release
./target/release/shellhopper
```

## Package a release

Each version includes a matching Markdown file in `releases/` with a short heading and paragraph per change. Existing users see these notes on launch until they click **OK**. Fresh installs skip the popup.

The packaging script builds a universal app for Apple silicon and Intel Macs, signs it with hardened runtime, creates a DMG, submits it to Apple for notarization, staples the approval ticket, and verifies the finished download.

```sh
DEVELOPER_ID_APPLICATION="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="ShellHopper-notary" \
./scripts/package-macos.sh
```

The finished disk image and its SHA-256 checksum are written to `dist/`. Upload both files to the GitHub release so installed copies can verify and download the update. Signing requires a Developer ID Application certificate, and `NOTARY_PROFILE` must name credentials stored with `xcrun notarytool store-credentials`.

## Local SSH fixture

The opt-in Docker/OpenSSH fixture under [`tests/fixtures/ssh`](tests/fixtures/ssh/README.md) binds to a random loopback port and creates disposable keys and configuration under `/tmp`. It does not modify your real SSH config or `known_hosts` file.

```sh
./tests/fixtures/ssh/start.sh
./tests/fixtures/ssh/stop.sh
```

## Contributing

Bug reports should include what you did, what you expected, what happened, and enough detail to reproduce it. Screenshots and exact SSH configuration relationships are especially helpful. Small pull requests that solve one real problem are much easier to review than ambitious plans to reinvent the terminal.

## License

ShellHopper is available under the [MIT License](LICENSE).
