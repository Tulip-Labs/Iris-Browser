// Iris's build number: Iris has no versions to speak of, but updates and releases need an
// order to compare, so this stays, and nothing shows it but `iris --version`, crash.log and
// the release tag. The tag keeps its first name, cef-vX.Y.Z (.github/workflows/release-cef.yml):
// copies already installed look for releases with that prefix, so it cannot change without
// leaving them behind (a decision for the owner). tools/repocheck.nim versions-linux checks
// this against packaging/release-notes-linux.md and the tag.
package iris

/// the version of this build
BUILD_VERSION :: "4.0.1"
