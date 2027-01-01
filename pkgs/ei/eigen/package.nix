# Eigen, header-only linear algebra, for preCICE
{ package }:
package {
  name = "eigen";
  uses = [ "cmake" ];
  cmake.defs = {
    BUILD_TESTING = false;
    EIGEN_BUILD_DOC = false;
    EIGEN_BUILD_TESTING = false;
    # the headers only, not its BLAS and LAPACK libraries
    EIGEN_BUILD_BLAS = false;
    EIGEN_BUILD_LAPACK = false;
  };
  tests.version = false; # headers only
}
