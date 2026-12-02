# Computer setup

Scripts to set up my computer.

## macOS setup

`macos.sh` sets up an Apple Silicon Mac running macOS 26 or later. It asks whether the Mac is a personal or work laptop and which email to use for Git (defaulting to the email Git already uses), then:

- Installs Homebrew, Oh My Zsh (agnoster theme) and the zsh-autosuggestions, zsh-syntax-highlighting and zsh-completions plugins
- Installs NVM and the latest Node.js LTS, and updates Node.js when a newer LTS is out (a newer non-LTS default, like Node.js 25, is kept)
- Installs apps and CLI tools with Homebrew, and sets up zoxide (the `z` command) in the shell; work and personal laptops get different apps. Apps already in /Applications that weren't installed with Homebrew (e.g. Office installed by IT) are skipped
- Installs pnpm, Claude Code (personal only) and the .NET 8, 10 and 11 SDKs with their own installers
- Installs Mac App Store apps with `mas`
- Configures Git, creates `~/Code` and sets Dock, Finder and trackpad preferences

The script can be run again: steps that are already done are skipped, and Homebrew packages, the zsh plugins, Node.js, pnpm and the .NET SDKs are updated to their latest versions. NVM is updated to the version pinned in the script. Any errors are listed again at the end of the run.

### Before you start

- Sign in to the App Store, so `mas` can install apps
- Have your administrator password ready; the script asks for it once

### Run the script

```sh
zsh macos.sh
```

Or make it executable with `chmod +x macos.sh` and run `./macos.sh`.

To skip the personal/work question, for example when running the script again, pass `--personal` or `--work`:

```sh
zsh macos.sh --work
```

### After the script

1. Launch QLMarkdown and Syntax Highlight once each to complete their Quick Look setup
2. In iTerm2, select **MesloLGS Nerd Font** in `Settings > Profiles > Text > Font` so the agnoster prompt displays correctly
3. Hide Recents, hard disks, Shared and Trash in `Finder > Settings > Sidebar`
4. Restart the Mac so all settings take effect
