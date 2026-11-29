---
name: release
description: Make a new release of Sound Recorder that brew users get with "brew upgrade". Use when the user asks to release, cut a release, publish a version, bump the version or tag a version.
---

# Release Sound Recorder

The release logic lives in `./oglimmer.sh release <version>`. Do not do the steps by hand.

1. Find the last version: `git tag --sort=-v:refname | head -1`.
2. Pick the next version. If the user gave none, ask: patch (fixes) or minor (new features).
   Show `git log --oneline <last tag>..HEAD` so they can decide.
3. Make sure the work is committed and pushed to master. The script stops on a dirty tree or when master is not in sync with origin.
4. Run `./oglimmer.sh release <version>` (no `v` prefix, for example `1.1`).
   It sets the version in `Info.plist`, builds (with self-checks), signs with Developer ID,
   notarizes (takes a few minutes) and staples the app, zips it, sets version and sha256
   in `Casks/sound-recorder.rb`, commits "Release v<version>", tags `v<version>`, pushes master and the tag,
   and uploads the zip as a GitHub release with `gh`.
5. Check the release installs from the tap:
   `brew update && brew upgrade --cask oglimmer/sound-recorder/sound-recorder` (or `brew install --cask` if not installed yet).
6. Check macOS accepts it: `spctl -a -vv "/Applications/Sound Recorder.app"` must say "accepted" and "Notarized Developer ID".

If the script stops with "No notary login", the user must run once (it asks for an app-specific password):
`! xcrun notarytool store-credentials notary --apple-id <apple id> --team-id SBFZ9G94BG`

If the push fails after the local commit and tag, fix the cause and push again with
`git push origin master v<version>`. Do not make a new tag.
If only the upload failed, run the retry command the script printed. It uses the same zip file.
Do not rebuild the zip: a new build has a different sha256 than the one in the cask.

## Notes

- Never run the release without the user asking for that exact version. It pushes a tag and a public GitHub release.
- After a change to the SwiftUI code or to signing, test a signed build first (see "Notes for maintainers" in README.md):
  the user opens the app and makes a short recording.
- If `brew upgrade` does not see the new version, run `brew update` first.
- Background and pitfalls (cask vs formula, sha256, `@State`): README.md, "Notes for maintainers".
