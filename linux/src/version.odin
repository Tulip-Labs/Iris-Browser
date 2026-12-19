// Iris's build number: Iris has no versions to speak of, but updates and releases need an
// order to compare, so this stays, and nothing shows it but `iris --version`, crash.log and
// the release tag, vX.Y.Z (.github/workflows/release-linux.yml). tools/repocheck.nim versions-linux checks
// this against packaging/release-notes-linux.md and the tag.
package iris

/// the version of this build
BUILD_VERSION :: "5.0.0"
