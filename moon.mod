name = "caassien/keyscope"

version = "0.4.0"

readme = "README.mbt.md"

repository = "https://github.com/caassien/keyscope"

license = "Apache-2.0"

keywords = [
  "plist",
  "nskeyedarchiver",
  "foundation",
  "apple",
  "serialization",
]

preferred_target = "wasm"

description = "Reads Apple's NSKeyedArchiver object graphs - the encoding behind .nib, NSUserDefaults and archived Foundation collections - from a binary property list, with no Apple framework required."

import {
  "moonbitlang/x@0.5.7",
}
