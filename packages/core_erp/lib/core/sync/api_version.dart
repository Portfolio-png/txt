/// The API contract this build was written against — the server's
/// `apiVersion` (backend/kernel/api-versions.js). Bumped together with it.
///
/// Every request says it (`X-Paper-Api-Version`), so the server can convert a
/// body written in an older shape to the current one. An outbox entry keeps
/// the version it was RECORDED at, not the version of the build that finally
/// sends it: a challan queued offline by an older build is still in that
/// build's shape (Docs/architecture/14-offline-data-and-versions.md).
const int kPaperApiVersion = 1;

/// The header a request names its API version in.
const String kApiVersionHeader = 'X-Paper-Api-Version';

/// The version an outbox entry recorded before entries carried one was
/// written for — every build before the header spoke version 1, which is also
/// what the server assumes of a request without the header.
const int kApiVersionBeforeTagging = 1;
