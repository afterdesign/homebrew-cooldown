> [!IMPORTANT]
> **This repository does not accept pull requests.** Feel free to fork it instead.

# brew cooldown

An external Homebrew command that installs and upgrades packages only once their current version has
been available in Homebrew for at least 48 hours. The only upgrades that do not wait are those of
formulae that are proven to fix a CVE in the installed version.

The cooldown gives the community time to notice a malicious or broken release. It does not detect
one itself.

## Installation

Homebrew only loads commands from taps, and only trusted ones. Trust just the command, not the
whole tap.

### From GitHub

```bash
brew tap afterdesign/cooldown
```

```bash
brew trust --command afterdesign/cooldown/cooldown
```

If you use a fork, keep the repository name `homebrew-cooldown` and replace `afterdesign` with its
owner.

### From a local directory

Link the directory as a tap. Run this in the project directory:

```bash
mkdir -p "$(brew --repository)/Library/Taps/local" && ln -s "$PWD" "$(brew --repository)/Library/Taps/local/homebrew-cooldown"
```

```bash
brew trust --command local/cooldown/cooldown
```

Changes to the files take effect immediately. Note that if the repository has an `origin`,
`brew update` treats it like any other tap: it may stash uncommitted changes and switch branches.
For everyday use, install from GitHub. Do not keep both taps, as they provide the same command.

### Removal

Run `brew cooldown unalias` first if you enabled the alias. Then, for the GitHub version:

```bash
brew untrust --command afterdesign/cooldown/cooldown
```

```bash
brew untap afterdesign/cooldown
```

For the local version, run `brew untrust --command local/cooldown/cooldown` and remove the link
`$(brew --repository)/Library/Taps/local/homebrew-cooldown`.

## Usage

```bash
brew cooldown outdated
```

```bash
brew cooldown upgrade --dry-run
```

```bash
brew cooldown upgrade jq ffmpeg
```

```bash
brew cooldown install ripgrep
```

Example output:

```
Package      Versions  Age     Decision  Reason
screen       5.0.4     5h 5m   hold      available in 1d 18h
mesa         26.3.3    3h 53m  hold      available in 1d 20h; dependency llvm 23.1.8: available in 7h 33m
```

| Option | Effect |
| --- | --- |
| `--hours=N` | Minimum age in hours. Defaults to `HOMEBREW_COOLDOWN_HOURS` or 48 |
| `--dry-run`, `-n` | Shows the decisions and the `brew` commands that would run. Installs nothing |
| `--exclude=a,b` | Leaves these packages out. A package that would have to upgrade an excluded dependency waits |
| `--ignore-cooldown=a,b` | Does not wait for these packages. Dependencies that are too new must be named too |
| `--json` | Prints the decisions as JSON on standard output |

**All other options are those of `brew install`, `brew upgrade` and `brew reinstall`**, such as
`--cask`, `--greedy`, `--build-from-source`, `--force`, `--appdir=...` or `--yes`. Homebrew's own
parser reads them, and `brew cooldown` takes them into account and passes them on. For a list, run
`command brew install --help`. `brew cooldown outdated` takes the options of `brew upgrade`.

`brew cooldown reinstall <package...>` follows the same rules.

Differences from plain `brew`:

- formulae and casks named together are installed by two separate `brew` commands;
- `--HEAD` has no version that can be dated, so it waits for `--ignore-cooldown`;
- files and URLs outside a tap are not installed: use `command brew install ...`;
- the dependencies of a cask are checked even with `--skip-cask-deps`.

The exit code is 1 if a package given by name was held or an installation failed. `upgrade` without
names exits with 0 even if some packages have to wait.

## Rules

- **Age** counts from the merge of the pull request that introduced the version, not from the commit
  date. A new `sha256`, `url`, patch or `revision` restarts the clock. Rebuilt bottles and cosmetic
  changes do not. A `>` before an age means "at least".
- **An unknown age** or an API error holds the package.
- **Dependencies** that Homebrew would install or upgrade must be old enough too. So must outdated
  packages that use the upgraded one, as `brew upgrade` upgrades them as well.
- **CVEs:** a formula does not wait if at least one CVE of the installed version is proven to be fixed
  in the new one. Proof is a version range in OSV, a fixing commit in the new release, or a patch in
  the formula. The dependencies needed for this upgrade do not wait either. The command lists the CVE
  IDs, these dependencies, CVEs without a proven fix, and packages that stay outdated. The exception
  also applies if the age is unknown.
- **New installations and casks** have no CVE exception.
- **Updates:** the command runs `brew update` once and then works with `HOMEBREW_NO_AUTO_UPDATE=1`. If
  you set this variable yourself, `brew update` does not run at all.

## GitHub token

Without a token, GitHub allows 60 requests per hour, which is enough for about 30 packages. Homebrew
uses `HOMEBREW_GITHUB_API_TOKEN` or the login of `gh` on its own. Known ages are stored in
`$(brew --cache)/cooldown/ages.json`. Once the limit is reached, packages wait and the reason says
when it resets.

## Alias for `brew install` and `brew upgrade`

Homebrew does not allow built-in commands to be overridden. An optional shell function `brew()`
redirects `install`, `reinstall` and `upgrade` to `brew cooldown` and passes on everything else
unchanged. Enable it and open a new terminal:

```bash
brew cooldown alias
```

This adds one line to your shell profile (`~/.zshrc` or the bash profile). With `--dry-run`, it only
shows the line. To undo it:

```bash
brew cooldown unalias
```

After switching taps, for example from the local one to GitHub, run `brew cooldown alias` again to
replace the outdated line. New terminals print a warning if the file with the function is missing.

You can also add the line by hand:

```
source "$(command brew --repository)/Library/Taps/afterdesign/homebrew-cooldown/shell/brew-cooldown.sh"
```

To skip the cooldown once:

```bash
command brew upgrade jq
```

The function **does not cover**:

- scripts, cron and `launchd`, as they do not read your shell profile;
- `brew bundle`, which runs `brew install` and `brew upgrade` itself;
- `brew version-install`, which also runs `brew install` itself;
- apps and tools that call `brew`, such as `topgrade` or graphical front ends;
- the full path `/opt/homebrew/bin/brew`, `sudo`, `env` and `xargs`;
- options before the command, such as `brew --verbose install jq`.

## Limitations

- Casks with `auto_updates` update themselves outside Homebrew. The cooldown cannot stop that.
- A cask with `version :latest` cannot be dated, so it always waits for `--ignore-cooldown`.
- A cask with `sha256 :no_check` can change its file without a change to its definition.
- A rebuilt bottle has new contents but does not restart the clock.
- Tools for unpacking a cask, such as `p7zip`, are recognised by the file extension or
  `container type:`. An unusual archive may install a tool that was not checked.
- Ages of packages from other taps are only known if the tap is on GitHub. Others wait.
- Formulae without a source that `brew vulns` supports have no CVE exception. Some fixes cannot be
  proven, in which case the normal cooldown applies.
- During an upgrade under the CVE exception, Homebrew's check of dependent packages is turned off if
  one of them has to wait.
- The command uses Homebrew's internal API, which may change without notice.

## Development

```bash
./test/run
```

```bash
brew style afterdesign/cooldown
```

The tests use the Ruby that comes with Homebrew, do not access the network and install nothing.
`brew style` checks the installed tap, so link your working directory as a tap to check local changes.
Design decisions and sources are described in [DESIGN.md](DESIGN.md).

## License

[MIT](LICENSE)
