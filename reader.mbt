// Bounds-checked reads of the primitives a binary plist is built from.
//
// `keyscope` reads untrusted bytes: a `.nib` pulled out of an app bundle, an
// `NSUserDefaults` file, an archive inside an Xcode artefact. A malformed one
// has to produce a typed error naming the field and offset, not an
// out-of-range read, so every access in the whole library goes through here.

///|
/// A readable window onto the bytes of a file.
///
/// `start` is usually 0; it is non-zero when the window covers one slice of a
/// container that holds several.
pub(all) struct Bounds {
  /// The whole buffer.
  bytes : Bytes
  /// First readable offset.
  start : Int64
  /// One past the last readable offset.
  limit : Int64
}

///|
/// Wraps a whole buffer as readable from 0 to its length.
pub fn Bounds::of_bytes(bytes : Bytes) -> Bounds {
  Bounds::{ bytes, start: 0L, limit: bytes.length().to_int64(), }
}

///|
/// Number of readable bytes.
pub fn Bounds::length(self : Bounds) -> Int64 {
  self.limit - self.start
}

///|
/// Fails unless `[offset, offset + size)` lies inside the readable range.
///
/// Every read below calls this first, so a length taken from the file can never
/// become an index past the end of the buffer.
pub fn Bounds::require(
  self : Bounds,
  offset : Int64,
  size : Int64,
  what : String,
) -> Unit raise KeyscopeError {
  if offset < self.start || size < 0L || offset + size > self.limit {
    raise OutOfBounds(what~, offset~, size~, limit=self.limit)
  }
}
