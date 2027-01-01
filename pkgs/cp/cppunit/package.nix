# C++ unit testing framework
{ package }:
package {
  name = "cppunit";
  platforms.posix = true;
  uses = [ "autotools" ];
  autotools.flags = [ "--disable-doxygen" ];
}
