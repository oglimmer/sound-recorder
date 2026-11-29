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
   It builds (with self-checks), sets the version in `Info.plist` and `Formula/sound-recorder.rb`,
   commits "Release v<version>", tags `v<version>` and pushes master and the tag.
5. Check the release installs from the tap:
   `brew update && brew upgrade oglimmer/sound-recorder/sound-recorder` (or `brew install` if not installed yet).
6. Tell the user to copy the app to /Applications (see `brew info oglimmer/sound-recorder/sound-recorder`).

If the push fails after the local commit and tag, fix the cause and push again with
`git push origin master v<version>`. Do not make a new tag.
