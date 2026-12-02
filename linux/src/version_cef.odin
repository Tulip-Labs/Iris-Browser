// Iris's build number: Iris has no versions to speak of, but updates and releases need an
// order to compare, so this stays, and nothing shows it but `iris --version`, crash.log and
// the release tag (cef-vX.Y.Z, .github/workflows/release-cef.yml). tools/repocheck.nim versions-cef
// checks this against packaging/release-notes-cef.md and the cef-v tag.
package iris

CEF_VERSION :: "3.7.1"

/// the version of this build
BUILD_VERSION :: CEF_VERSION
