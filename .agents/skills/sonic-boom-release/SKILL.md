---
name: sonic-boom-release
description: Use for Sonic Boom release preparation, version metadata, release notes, signing, packaging, tag checks and publishing a macOS release. Also use when a feature or fix is scheduled to ship. Skip routine development builds and ordinary merges with no release planned.
---

# Sonic Boom release

Distinguish preparing a release, making a package and publishing it. Follow the user's requested scope. A merged change may ship together with later changes. Confirm the intended version and included commits before tagging.

## Before the release PR merges

1. Check the agreed version against `CFBundleShortVersionString` and confirm the build number in `app/Info.plist`. Keep the bundle identifier unchanged.
2. Include a nonempty `## <version>` section in `CHANGELOG.md`. Cover everything shipping since the previous public version. Record details and verification gaps in `.archive/release-log.md` locally.
3. Check the diff, build and tests, including release and update paths affected by the change. Use the live verification skill for real app behavior and microphone checks. Keep evidence tied to the tested revision.
4. Keep tracked edits on the reviewed branch. Confirm the user has approved merging and the PR has merged before tagging the final commit.

## Tag the authorized version

Verify the exact merge commit and compare its version to the planned tag. Check both local and remote tags. Reuse an existing tag only if it resolves to the intended commit. Never move or delete a published tag.

For a new authorized tag, substitute the verified version and commit.

```sh
git tag -a "v$version" "$merge_sha" -m "Sonic Boom $version"
git push origin "refs/tags/v$version"
```

## Package and test

Use a clean Apple Silicon checkout at the exact tag with Apple Command Line Tools. The packaging script replaces `dist/` and rebuilds `build/Sonic Boom.app`. Preserve any needed prior output or use a separate clean worktree.

Use the existing **Sonic Boom Signing** certificate. Verify it matches the signer of the previous release. A different certificate with the same name breaks update continuity. Stop if the identity is unavailable or mismatched.

```sh
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' app/Info.plist)"
scripts/package.sh
(cd dist && shasum -a 256 -c SHA256SUMS)
```

Review the generated zip, checksum and `dist/release-notes.md`. Extract the zip in a disposable directory. Verify the signature, version, build number and release distribution marker. Open the extracted candidate, exercise it through Computer Use and confirm the intended playback and update behavior. Distinguish tests of a source build from tests of this exact package. Report any gaps.

## Publish

Publishing is a separate external action. When authorized, confirm the remote tag and repository, check for an existing release and use the command printed by the packaging script. Verify the published tag, notes, zip and SHA256SUMS against the reviewed local artifacts. Record the release URL, verification results and any untested upgrade paths in the local release log.
