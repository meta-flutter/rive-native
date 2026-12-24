# Changelog fragments

PRs never edit `CHANGELOG.md` directly. A PR that changes `rive_native` for the people who use it adds a fragment file here, and the release turns the fragments into the new version's section with `dev/combine_flutter_changelog.py`. Concurrent PRs no longer conflict on the changelog.

## When to add one

Only for a change someone using `rive_native` in their app will notice: a bug fix, a breaking change, a new or changed public API, or a performance improvement.

No fragment for a feature or change made for the Rive editor, a refactor, tests or CI. C++ runtime changes get none either: the release covers them with one runtime update bullet. When in doubt, ask whether a Flutter developer reading the release notes needs to know.

A fix for an issue reported on [rive-app/rive-flutter](https://github.com/rive-app/rive-flutter/issues), C++ fixes included, gets a fragment here and in `packages/rive_flutter/changelog.d`, ending with `See [#N](https://github.com/rive-app/rive-flutter/issues/N).` A change that only shows through the `rive` package's own API, such as `RiveWidgetController`, goes in `packages/rive_flutter/changelog.d` alone.

## Writing one

Name the file `<branch>.<section>.md`: your branch name with `/` replaced by `-`, and a section of `changes`, `performance` or `fixes`. For example `flutter-file-enums-dispose.fixes.md`. A PR with entries in two sections adds two files. Never add a bullet to someone else's fragment: two PRs editing one file conflict again.

The file holds one or more `- ` bullets, written as they will appear in the changelog. Start with the platform when the change is platform-specific, say what happens now and what happened before, and start breaking changes with `Breaking:`. Indent a bullet's wrapped lines and code blocks with spaces; the script refuses any other line, preview included.

```markdown
- Web: `File.enums` returns an empty list after `dispose()`, as on native. It threw a `TypeError`.
```

To see the section the next release would write, pass its version (not the current one) and run from the repo root:

```sh
dev/combine_flutter_changelog.py packages/rive_native <version> --preview
```
