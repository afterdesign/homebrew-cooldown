# Design of `brew cooldown`

Based on Homebrew `7.0.22-10-ga0c65db`, as of 2026-12-22. Paths without a prefix are relative to
`$(brew --repository)/Library/Homebrew`. Line numbers refer to that version.

Findings are marked **[S]** if read in the source and **[T]** if tested by running it.

## 1. External commands

| Kind | File | Parser and `--help` |
| --- | --- | --- |
| Ruby `AbstractCommand` | `cmd/cooldown.rb` in a tap | `cmd_args`, generated help |
| Any program | `cmd/brew-cooldown` or in `PATH` | Its own; help from `#:` lines or `--help` |
| Legacy Ruby | `brew-cooldown.rb` | No `AbstractCommand#run` |

Sources: [External Commands](https://docs.brew.sh/External-Commands), `commands/paths.rb:62-89`.

- An `AbstractCommand` is only looked up in the `cmd/` directories of taps, not in `PATH`
  (`commands/paths.rb:67`). [S]
- The parser rejects unknown options. [S]
- The internal Ruby API may change without notice, as the documentation warns. [S]
- Variables with `token`, `key` and the like are only hidden while the command file is loaded
  (`commands/paths.rb:69`), so the GitHub token is available in `run`. [S]

**Trust.** Since Homebrew 6.0, unofficial taps must be trusted explicitly
([Tap Trust](https://docs.brew.sh/Tap-Trust)), which `trust/packages.rb:34-44` enforces. Trusting the
command alone is enough: `brew trust --command <user>/<tap>/cooldown`.

**Decision.** A Ruby `AbstractCommand` provides the parser, `--help`, dependency lists and a GitHub
client without further packages. `cmd/cooldown.rb` is thin and the logic is in `lib/`. Access to
Homebrew, GitHub and OSV is in separate adapters that the tests replace.

## 2. Overriding `install` and `upgrade`

**This is not possible natively.** [S]

| Place | What it does |
| --- | --- |
| `brew.rb:92` | **Decides**: checks built-in commands first (`valid_internal_cmd?`) |
| `brew.rb:94` | Only looks for external commands in `unless internal_cmd` |
| `brew.sh:643-648` | The same for built-in commands written in bash |
| `commands/paths.rb:101-109` | The same order when looking for a command's file, e.g. for `--help` |
| `aliases/alias.rb:71` | `brew alias` rejects reserved names; the list is in `aliases/aliases.rb:16-21` |

`HOMEBREW_FORCE_BREW_WRAPPER` is retired ("No longer used", `env_config.rb:439-443`).

**Decision.** An optional shell function `brew()` for zsh and bash redirects `install`, `reinstall`,
`upgrade` and `outdated`. `command brew ...` bypasses it. It does not work in scripts, cron, `brew bundle`, graphical
apps or for calls by full path. `brew cooldown reinstall` exists because `reinstall` can bring in a new
version too.

Scripts and people pipe `brew outdated`, so `brew cooldown outdated` runs that command itself unless it
prints to a terminal without `--json` or `--quiet`. Only then does it show the decisions, for the packages
that Homebrew's own `outdated` class selects.

## 3. Age of a version

### What is available

`brew info --json=v2` has no release date. It does have `ruby_source_path`,
`ruby_source_checksum.sha256` and `tap_git_head`, for both formulae and casks. [T]

| Source | Assessment |
| --- | --- |
| Commit date | **Unsuitable.** It precedes the merge and is set by the author |
| **`mergedAt` of the pull request** | **Used.** Time from GitHub's servers, the moment of publication in the tap |
| Date of the bottle image in GHCR | Date of the build, not of publication; casks have none |
| Commit subject ("jq 1.8.2") | Only a convention, not a basis for decisions |
| Local clone of homebrew/core | Cannot be assumed to exist |

For example, `ffmpeg 9.1` [T] was committed on 2026-11-21 at 07:28 UTC and merged on 2026-11-23 at
17:18 UTC, **57 hours** later. Counting from the commit, the tool would have let this version through
the moment it was published.

### Algorithm

1. Get the latest commits of `ruby_source_path` with the file contents and pull requests.
2. Find the commit where the SHA-256 of the file matches `ruby_source_checksum`. This ties the history
   to the definition that Homebrew will actually install. Without a match, hold.
3. Compute a fingerprint of the version for each older file, without running its Ruby code:
   - formula: `url`, `version`, `tag`, `revision` (also of a commit), `sha256`, `version_scheme` and
     patches, without the `bottle do` block;
   - cask: `version`, `sha256`, `url`.
4. Go back while the fingerprint stays the same. The oldest such commit introduced the version.
5. The age counts from the `mergedAt` of its pull request into the main branch. If the commit has no
   pull request, use the next later one with the same fingerprint, which can only understate the age.
   Without one, hold.

| Change | Clock |
| --- | --- |
| New version | Restarts |
| Same version, other `sha256` or `url` | Restarts, as it is another file |
| `revision` (e.g. `9.1` to `9.1_1`) | Restarts, as Homebrew treats it as an upgrade |
| Rebuilt bottle, `manifest_sha256` | Continues |
| Description, livecheck, sandbox, tests | Continues |

If a change is unclear, the fingerprint differs and the package waits, so mistakes are on the safe side.

### Other taps

Homebrew keeps full clones of other taps, so their history is read locally. The time of publication
comes from the GitHub Activity API (`/repos/{owner}/{repo}/activity`), which has the time of each push
as seen by the server and works without a login for public repositories. [T] For taps outside GitHub or
without this data, hold.

### Limits, cache, token

- The limit is 60 requests per hour without a token and 5000 with one. [T]
- **With a token,** GraphQL returns the history, file contents and pull requests of several packages at
  once. GitHub gives up on a query after 10 seconds and needs 1 to 3 seconds per package [T], so there
  are 3 packages per query and 4 parallel connections. If a query fails, each of its packages is asked
  for alone.
- **Without a token,** there are 2 REST requests per package (commits and pull requests), and the
  contents come from `raw.githubusercontent.com`. This is enough for about 30 packages per hour.
- Homebrew finds the token itself: `HOMEBREW_GITHUB_API_TOKEN`, then `gh`, then the keychain
  (`utils/github/api/credentials.rb`). [S] It is never stored or printed.
- With `HOMEBREW_NO_GITHUB_API`, Homebrew's client returns `{}` (`utils/github/api/rest.rb`). [S] This
  counts as an unknown age.
- The cache is in `$(brew --cache)/cooldown/`, by tap, path and `ruby_source_checksum`. The publication
  time of given contents does not change, so entries do not expire. Errors are not stored.
- Once the limit is reached, packages are held with the time of the reset. The tool does not wait.

## 4. `brew vulns` and `--vulnerable`

Documentation: [Vulnerability Management](https://docs.brew.sh/Homebrew-Vulnerability-Management).

### `brew vulns --json`

Structure (`vulns/output.rb:74-105`) [S][T]:

```json
{
  "findings": [{
    "formula": "yq", "version": "4.55.1", "tag": "v4.55.1", "repo_url": "https://...",
    "vulnerabilities": [{
      "id": "CVE-...", "severity": "UNKNOWN", "summary": "...",
      "aliases": [], "fixed_versions": ["<version or commit SHA>"]
    }],
    "patched": []
  }],
  "skipped_formulae": [], "checked": 62, "complete": false,
  "outdated_without_sbom": [], "unscanned_formulae": {}
}
```

- It scans the **installed** version, using its SBOM. It does not scan casks.
- Exit code 1 means vulnerabilities or an incomplete scan, so it does not tell these cases apart.
- `fixed_versions` can be a commit SHA, so comparing version numbers is not enough.
- Formulae without a supported source are skipped and get no CVE exception.

### `brew outdated --vulnerable` and `brew upgrade --vulnerable`

- `outdated --vulnerable --json=v2` has the usual `outdated` format and **no CVE IDs**
  (`cmd/outdated.rb:187-226`).
- Both select packages with `Vulns.select_vulnerable` (`vulns.rb:29-39`). A single candidate that cannot
  be checked makes the whole command fail.
- According to the option's description, the new version need not fix the vulnerability.

The exception is therefore not based on `--vulnerable` but on the data behind `brew vulns`.

### When a CVE counts as fixed

The absence of a CVE from OSV's results for the new version **proves nothing**. A query for the
nonexistent `yq v99.0.0` returned an empty list. [T] A fresh release can look the same.

One of three kinds of positive proof is required:

1. the new version is past the `fixed` boundary of a version range in OSV;
2. the tag of the new version contains the fixing commit (`GitHub::PatchInclusion`);
3. the new formula has a patch whose `resolves` names the CVE.

In addition, OSV must not list the new version as affected. Without proof, the normal cooldown applies.
Only entries with a `CVE-` ID count, whether their own or in `aliases`. One proven fix is enough for the
exception, and the remaining CVEs are listed.

## 5. Decision and installation

1. One `brew update`, then `HOMEBREW_NO_AUTO_UPDATE=1` for everything else. The variable prevents Git
   updates (`utils/auto-update.sh:23`) and another download of the API data (`api.rb:66-69`). [S] If the
   user has set it, the first `brew update` is skipped too.
2. The dependencies come from `FormulaInstaller#compute_dependencies` (`formula_installer.rb:707`), the
   same code that the installation uses. It knows that a compatible older dependency can stay. It may
   download a small bottle manifest, even with `--dry-run`.
3. A dependency that is too new holds the package. Under the CVE exception, only dependencies from this
   list pass, and each one is printed.
4. The installation is a plain `brew upgrade` or `brew install` with an explicit list of names. It never
   runs without names, as that would upgrade everything.

**Dependents.** `brew upgrade X` also upgrades outdated packages that *use* X
(`upgrade/dependents.rb:84-95`), which would bypass the cooldown. Therefore:

- in a normal upgrade, a dependent that is too new holds X as well;
- under the CVE exception, X is upgraded with `HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1`, and the tool
  warns which packages were left behind and may need an upgrade. The variable also turns off the check
  for broken library links.

`brew cooldown install X` for an installed, outdated X works like `upgrade`.

**Options.** The parser of the real command reads its options (`BrewCommand`), and they are passed on.
Homebrew does not allow `--formula` together with cask options and the other way round, so each group
only gets its own; `Parser#conflicts` tells them apart. Options set by environment variables are not
passed on, as the `brew` command that is run reads them itself.

**`--dry-run`** prints the `brew` commands instead of running them, as `brew reinstall` has no
`--dry-run`.

**Casks.** Homebrew only knows all dependencies of a cask after downloading its file, so the tool for
unpacking it is guessed from the file extension.

## 6. Configuration and statistics

**File.** `cooldown.yml` is in Homebrew's directory for user settings (`HOMEBREW_USER_CONFIG_HOME`), next
to `trust.json`. YAML can have comments and Homebrew's Ruby can read it without further packages, but
it has pitfalls: the last of two equal keys wins, and some plain words become other types. `ConfigFile`
therefore reads the syntax tree instead of the converted values. It refuses equal keys, unknown keys and
times without a unit. An error stops the command, because a rule that is ignored could let through a
version that is too new.

`config set` and `config unset` change single lines, so comments stay. The result is parsed again and
must match the intended rules. Otherwise the file is left alone.

**Statistics.** `stats` rebuilds past versions with the same fingerprint as the cooldown and works out
when each would have been old enough. It uses commit dates, not merge times, as this needs far fewer
data and only has to be roughly right. Other taps are read from their local clones without GitHub. No decision depends on it.

There is no automatic shortening of the cooldown after a long wait. It would lower the protection
without the user's knowledge, and for the packages with the most releases.

## 7. Limitations

- The cooldown gives time to notice a malicious release but does not detect it.
- Time counts from the publication in Homebrew, not from the release by the program's author.
- A rebuilt bottle has new contents but does not restart the clock.
- Casks with `auto_updates` update themselves outside Homebrew. `brew outdated` skips them by default.
- `version :latest` and `--HEAD` have no version to date, so they always wait.
- If Homebrew's internal API changes, the tool is meant to hold packages, not to let them through.

## 8. Tests

- Homebrew's Ruby comes without `minitest`. [T] `test/support.rb` has a small replacement, so there are
  no further dependencies.
- `brew style` is a developer command and turns on developer mode permanently (`brew.sh:606-616`). [S]

## 9. Not verified

- The whole CVE exception for an installed, outdated package. The assessment of CVEs alone was checked
  on real data with simulated older versions of `jq`, `curl`, `xz`, `git` and `wget`.
- An exhausted GitHub limit. It was checked with a simulated error in the real client.
- How far back the Activity API goes for every tap.
