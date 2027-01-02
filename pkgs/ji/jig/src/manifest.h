// The two-key scheme shared by the C and rustc modes.
//   k1 = H(tool, cwd, normalised args, primary source bytes)   -> manifest
//   k2 = H(k1, manifest)                                        -> artifacts
// A manifest has one line for each other thing the compiler looked at, and is valid while all of them hold:
//   path\tid     an input and its identity (Store::InputId)
//   !path        a lookup that found nothing
//   $NAME=hash   a variable compiled in, "$NAME" when it was unset
// Store hashes in paths are masked in content mode.
#pragma once

#include <expected>
#include <span>
#include <string>
#include <string_view>
#include <vector>

#include "keys.h"

namespace jig {

class CacheClient;

// Prerequisites of the first rule of a make-style depfile. With -MP the compiler appends one
// phony "header:" rule per header. Those are not read.
auto ParseDepfile(std::string_view text) -> std::vector<std::string>;

struct Manifest {
  std::string text;
  ResultKey result_key;
  // false: an input that exists has no identity (a thin archive whose member is missing or thin).
  // Such a manifest would leave that input out and match whatever it holds later: never store it
  bool complete = true;
};

// Both ask the daemon (one round trip) for the identities of store files first, so only build-tree
// inputs are hashed here. An unconnected client just means everything is hashed locally.

// one IDS round trip for the store files among `paths`. InputId then finds them without hashing
void PrefetchIdentities(CacheClient& cache, std::span<const std::string> paths);

// `inputs` minus `primary_source` (already in k1) and minus unreadable paths. `absent`: paths the
// compiler looked up and did not find, relative ones against the cwd. `env`: names of variables. Their
// values come from our own environment, which the compiler inherits
auto BuildManifest(CacheClient& cache, const RequestKey& request_key, std::span<const std::string> inputs,
                   std::string_view primary_source, std::span<const std::string> absent = {},
                   std::span<const std::string> env = {}) -> Manifest;

// Recompute k2 from a stored manifest, or say what changed first: "inputs-changed:<path>",
// "appeared:<path>" or "env-changed:<name>"
auto ValidateManifest(CacheClient& cache, const RequestKey& request_key, std::string_view manifest_text)
    -> std::expected<ResultKey, std::string>;

// k1 -> manifest -> k2, or why not ("new-key" when k1 has no manifest)
auto FindResult(CacheClient& cache, const RequestKey& request_key) -> std::expected<ResultKey, std::string>;

}  // namespace jig
