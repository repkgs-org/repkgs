# language guessing by n-gram text categorization, with its fingerprints
{ package }:
package {
  name = "libexttextcat";
  platforms.posix = true;
  uses = [ "autotools" ];
}
