# Panely patches to SwiftTerm

This is SwiftTerm 1.99.0 (revision `2dad6a1e516f755bed77cf9bbd09455062f54758`, MIT, see `LICENSE`) with the
sample app, tools, web and docs folders removed. Everything Panely changed is marked `PANELY` in the source.
To upgrade, take the new release, drop it in place and re-apply the three changes below.

## Dotless relative paths as links

Upstream only links a bare relative path (`store/out/en/foo.png`) when it contains a dot, so that `and/or` or `km/h`
are not links. A folder such as `store/out/en/` was therefore never clickable. The patch matches those paths too,
but keeps one only when the host confirms it exists.

- `Sources/SwiftTerm/Terminal.swift`
  - `ghosttyImplicitLinkRegex`: extra branch `dotlessBareRelativePathBranch`.
  - `suppressGhosttyLikeMatch`: drops a dotless bare relative match unless `implicitPathValidator` accepts it
    (without a validator such matches are dropped, which is the upstream behaviour). This one function serves hover,
    click and links that wrap across rows.
  - `isDotlessBareRelativePath`, new helper.
  - `Terminal.implicitPathValidator`, new `@Sendable (String) -> Bool` hook.
- `Sources/SwiftTerm/Mac/MacTerminalView.swift`: `TerminalView.implicitPathValidator` forwards to the terminal.
