# nixbot effects (docs/EFFECTS.md in github:Mic92/nixbot). nixbot takes `onEvent` from the default
# branch, so a pull request cannot change the check that judges it.
{ nixpkgs, nixbot }:
_:
let
  pkgs = nixpkgs.legacyPackages.x86_64-linux;
  rig = import ./rig.nix { inherit pkgs; };
  inherit (import "${nixbot}/herculesCI/effects-lib.nix" { inherit pkgs; }) mkEffect;
in
{
  # title and description against README.md "Pull requests". The event has no description, hence
  # the forge API.
  onEvent.pull_request.pr-format = mkEffect {
    inputs = [
      pkgs.curl
      pkgs.jq
      rig
    ];
    secretsMap.github.type = "GitToken";
    effectScript = ''
      url=$(jq -r .pullRequest.url "$NIXBOT_EVENT_JSON")
      api=$(printf '%s' "$url" | sed -nE 's|^https://github.com/([^/]+/[^/]+)/pull/([0-9]+)$|https://api.github.com/repos/\1/issues/\2|p')
      [ -n "$api" ] || { echo "not a GitHub pull request: $url"; exit 1; }
      get() { curl -sSf -H "Authorization: Bearer $(readSecretString github .token)" -H "Accept: application/vnd.github+json" "$1"; }
      get "$api" > pr.json
      jq -r '.body // ""' pr.json > body.md
      if problems=$(rig tool ${../tools/pr-format.star} -- "$(jq -r .title pr.json)" body.md); then
        # only to replace an earlier report: a comment on each correct pull request is noise
        if get "$api/comments?per_page=100" | jq -e 'any(.[]; .body | contains("<!-- nixbot:pr-format -->"))' > /dev/null; then
          nixbot-pr-comment --replace-marker pr-format "The title and the description match the format of the README."
        fi
      else
        printf '%s\n' "$problems"
        printf 'The title or the description does not match the format of the README, section "Pull requests":\n\n%s\n\nCorrect it, then start the effect `pr-format` again on the nixbot build page. A new push does that too.\n' "$problems" \
          | nixbot-pr-comment --replace-marker pr-format
        exit 1
      fi
    '';
  };
}
