'use strict';

// Converters from an older request shape to the next one (kernel/api-versions.js).
//
// Empty while the API is at version 1. When a change renames a field a client
// sends, or changes what a value means, bump API_VERSION and add a step here:
//
//   {
//     from: 1,                        // converts a version-1 body to version 2
//     method: 'POST',
//     path: '/api/challans',          // :param segments match anything
//     note: 'qty → quantity (2027-01)',
//     up(body) {
//       if (!body || body.quantity !== undefined) return body;
//       const { qty, ...rest } = body;
//       return { ...rest, quantity: qty };
//     },
//   },
//
// Rules for a step:
//   - It is a pure function of the body: no database, no clock. The same
//     queued write converts the same way however many times it is sent.
//   - It accepts a body already in the new shape and returns it unchanged — a
//     client may send the new field under an old version number.
//   - It throws when the old body cannot be converted honestly; the write is
//     then refused (400 api_version_conversion_failed) and a person sees it.
//   - It is removed only when GET /api/system/api-versions shows nobody has
//     sent its version for long enough, and OLDEST_CONVERTIBLE moves past it.

module.exports = [];
