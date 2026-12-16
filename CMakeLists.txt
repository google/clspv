# Copyright 2017 The Clspv Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.


cmake_minimum_required(VERSION 3.22.1)

# Enable ccache if installed. Use all default options currently:
# https://ccache.dev/manual/latest.html#_configuration_options
find_program(CCACHE_FOUND ccache)
if(CCACHE_FOUND)
    set_property(GLOBAL PROPERTY RULE_LAUNCH_COMPILE ccache)
endif(CCACHE_FOUND)

if(NOT COMMAND find_host_package)
  macro(find_host_package)
    find_package(${ARGN})
  endmacro()
endif()

# Tests require Python3
find_package(Python3 REQUIRED COMPONENTS Interpreter)

# If we are the parent CMakeLists.txt, need to declare a project
if(CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
  project(clspv)
endif()

set(CMAKE_CXX_STANDARD 17)

if (WIN32)
  # Increase stack size for executables to 10MB to prevent stack overflow
  # during recursive compiler passes in debug builds.
  set(_is_exe "$<STREQUAL:$<TARGET_PROPERTY:TYPE>,EXECUTABLE>")
  add_link_options("$<$<AND:$<CONFIG:Debug>,${_is_exe}>:LINKER:/STACK:10000000>")
endif()

# Make sure CMAKE_BUILD_TYPE gets a value because we rely on it for
# running unit tests correctly on Windows.
if (NOT DEFINED CMAKE_BUILD_TYPE)
  message(STATUS "CMAKE_BUILD_TYPE was not specified, defaulting to Debug")
  set(CMAKE_BUILD_TYPE Debug)
endif()

# Check if required third-party dependencies exist.
macro(use_component path)
if(NOT IS_DIRECTORY ${path})
  message(FATAL_ERROR "Required component '${path}' does not exist! Please run 'python utils/fetch_sources.py' in the '${CMAKE_CURRENT_SOURCE_DIR}' folder.")
endif()
endmacro()

option(CLSPV_SHARED_LIB "Build shared lib of clspv (tools will use shared linkage to libclspv_core.so)" OFF)

option(SKIP_CLSPV_INSTALL "Skip installation" ${SKIP_CLSPV_INSTALL})
if(NOT ${SKIP_CLSPV_INSTALL})
  set(ENABLE_CLSPV_INSTALL ON)
endif()

option(SKIP_CLSPV_TOOLS_INSTALL "Skip installation" ${SKIP_CLSPV_TOOLS_INSTALL})
if(NOT ${SKIP_CLSPV_TOOLS_INSTALL})
  set(ENABLE_CLSPV_TOOLS_INSTALL ON)
endif()

if(${CMAKE_CXX_COMPILER_ID} MATCHES "GNU")
  # GCC 7.3 complains about LLVM code: RetryAfterSignal in lib/Support/Process.cpp
  # Silence that warning for now.
  # TODO(dneto): Upgrade to newer LLVM to avoid this issue.
  add_compile_options("-Wno-noexcept-type")
endif()

if (NOT DEFINED SPIRV_HEADERS_SOURCE_DIR)
  set(SPIRV_HEADERS_SOURCE_DIR ${CMAKE_CURRENT_SOURCE_DIR}/third_party/SPIRV-Headers)
  use_component(${SPIRV_HEADERS_SOURCE_DIR})
endif()

if (NOT DEFINED SPIRV_TOOLS_SOURCE_DIR)
  set(SPIRV_TOOLS_SOURCE_DIR ${CMAKE_CURRENT_SOURCE_DIR}/third_party/SPIRV-Tools)
  use_component(${SPIRV_TOOLS_SOURCE_DIR})
endif()

option(CLSPV_BUILD_SPIRV_DIS "Enable build of spirv-dis if the target does not exist" ON)
if (NOT TARGET spirv-dis AND CLSPV_BUILD_SPIRV_DIS)
  # First tell SPIR-V Tools where to find SPIR-V Headers
  set(SPIRV-Headers_SOURCE_DIR ${SPIRV_HEADERS_SOURCE_DIR})

  # Bring in the SPIR-V Tools repository
  add_subdirectory(${SPIRV_TOOLS_SOURCE_DIR}
      ${CMAKE_CURRENT_BINARY_DIR}/third_party/SPIRV-Tools EXCLUDE_FROM_ALL)
endif()

set(CMAKE_POSITION_INDEPENDENT_CODE ON)

option(ENABLE_CLSPV_OPT "Enable the clspv-opt driver." ON)

option(EXTERNAL_LLVM "Use an externally built LLVM instead of the LLVM monorepo" OFF)
if (${EXTERNAL_LLVM})
  if (NOT DEFINED CLSPV_LLVM_SOURCE_DIR)
    message(FATAL_ERROR "External LLVM requires CLSPV_LLVM_SOURCE_DIR to be specified")
  endif()
  if (NOT DEFINED CLSPV_CLANG_SOURCE_DIR)
    message(FATAL_ERROR "External LLVM requires CLSPV_CLANG_SOURCE_DIR to be specified")
  endif()
  if (NOT DEFINED CLSPV_LLVM_BINARY_DIR)
    message(FATAL_ERROR "External LLVM requires CLSPV_LLVM_BINARY_DIR to be specified")
  endif()
  if (NOT DEFINED CLSPV_EXTERNAL_LIBCLC_DIR)
    message(FATAL_ERROR "External LLVM requires CLSPV_EXTERNAL_LIBCLC_DIR to be specified")
  endif()

  # LLVM writes its CMake package files to lib${LLVM_LIBDIR_SUFFIX}/cmake, also
  # in a build tree, e.g. lib64/cmake when built with LLVM_LIBDIR_SUFFIX=64.
  # Search for them instead of assuming lib/cmake. Both directories can also be
  # given directly with CLSPV_LLVM_CMAKE_DIR and CLSPV_CLANG_CMAKE_DIR.
  #
  # On 64-bit multilib systems lib can hold 32-bit libraries, so prefer lib64.
  if (CMAKE_SIZEOF_VOID_P EQUAL 8)
    set(CLSPV_LLVM_LIBDIRS lib64 lib)
  else()
    set(CLSPV_LLVM_LIBDIRS lib lib64)
  endif()
  if (DEFINED LLVM_LIBDIR_SUFFIX)
    list(PREPEND CLSPV_LLVM_LIBDIRS lib${LLVM_LIBDIR_SUFFIX})
  endif()
  list(TRANSFORM CLSPV_LLVM_LIBDIRS APPEND /cmake/llvm
    OUTPUT_VARIABLE CLSPV_LLVM_CMAKE_SUFFIXES)
  list(TRANSFORM CLSPV_LLVM_LIBDIRS APPEND /cmake/clang
    OUTPUT_VARIABLE CLSPV_CLANG_CMAKE_SUFFIXES)

  # NO_CMAKE_FIND_ROOT_PATH: when cross-compiling, the LLVM build directory is
  # usually outside of the sysroot.
  find_path(CLSPV_LLVM_CMAKE_DIR LLVMConfig.cmake
    PATHS ${CLSPV_LLVM_BINARY_DIR}
    PATH_SUFFIXES ${CLSPV_LLVM_CMAKE_SUFFIXES}
    NO_DEFAULT_PATH
    NO_CMAKE_FIND_ROOT_PATH)
  if (NOT CLSPV_LLVM_CMAKE_DIR)
    message(FATAL_ERROR "Could not find LLVMConfig.cmake in ${CLSPV_LLVM_BINARY_DIR}, "
                        "specify its directory with CLSPV_LLVM_CMAKE_DIR")
  endif()
  find_path(CLSPV_CLANG_CMAKE_DIR ClangConfig.cmake
    PATHS ${CLSPV_LLVM_BINARY_DIR}
    PATH_SUFFIXES ${CLSPV_CLANG_CMAKE_SUFFIXES}
    NO_DEFAULT_PATH
    NO_CMAKE_FIND_ROOT_PATH)
  if (NOT CLSPV_CLANG_CMAKE_DIR)
    message(FATAL_ERROR "Could not find ClangConfig.cmake in ${CLSPV_LLVM_BINARY_DIR}, "
                        "specify its directory with CLSPV_CLANG_CMAKE_DIR")
  endif()
else()
  # Setup to use the LLVM monorepo.
  if (NOT DEFINED CLSPV_LLVM_SOURCE_DIR)
    set(CLSPV_LLVM_SOURCE_DIR ${CMAKE_CURRENT_SOURCE_DIR}/third_party/llvm/llvm)
  endif()

  if (NOT DEFINED CLSPV_CLANG_SOURCE_DIR)
    set(CLSPV_CLANG_SOURCE_DIR ${CMAKE_CURRENT_SOURCE_DIR}/third_party/llvm/clang)
  endif()

  use_component(${CLSPV_LLVM_SOURCE_DIR})
  use_component(${CLSPV_CLANG_SOURCE_DIR})

  # Kokoro bots have older toolchains so make that LLVM check a warning.
  option(LLVM_TEMPORARILY_ALLOW_OLD_TOOLCHAIN "" ON)
  # Do not include LLVM test targets so they are not built as part of 'all'.
  option(LLVM_INCLUDE_TESTS "" OFF)
  set(CLSPV_LLVM_BINARY_DIR ${CMAKE_CURRENT_BINARY_DIR}/third_party/llvm)

  # First tell LLVM where to find clang.
  set(LLVM_EXTERNAL_CLANG_SOURCE_DIR ${CLSPV_CLANG_SOURCE_DIR})
  set(LLVM_ENABLE_PROJECTS clang CACHE STRING "LLVM enabled projects for clspv")
  # Do not build ClangIR support to avoid pulling in MLIR.
  set(CLANG_ENABLE_CIR OFF)

  # Also tell LLVM where to find libclc if required.
  if (NOT DEFINED CLSPV_EXTERNAL_LIBCLC_DIR)
    if (NOT DEFINED CLSPV_LIBCLC_SOURCE_DIR)
      set(CLSPV_LIBCLC_SOURCE_DIR ${CMAKE_CURRENT_SOURCE_DIR}/third_party/llvm/libclc)
    endif()
    use_component(${CLSPV_LIBCLC_SOURCE_DIR})

    include(${CLSPV_LIBCLC_SOURCE_DIR}/cmake/caches/spirv-vulkan.cmake)

    # Tell LLVM to build the native target (needed to build libclc).
    set(CLSPV_LLVM_TARGETS_TO_BUILD "Native")
  endif()

  # Tell LLVM not to build any targets.
  set(LLVM_TARGETS_TO_BUILD "${CLSPV_LLVM_TARGETS_TO_BUILD}"
      CACHE STRING "Semicolon-separated list of targets to build, or \"all\".")

  # Then pull in LLVM for building.
  add_subdirectory(${CLSPV_LLVM_SOURCE_DIR} ${CLSPV_LLVM_BINARY_DIR} EXCLUDE_FROM_ALL)

  # Ensure clspv and LLVM use the same build options (e.g. -D_FILE_OFFSET_BITS=64).
  list(APPEND CMAKE_MODULE_PATH ${CLSPV_LLVM_SOURCE_DIR}/cmake/modules/)
  include(HandleLLVMOptions)

  # LLVM_INCLUDE_TESTS=OFF skips adding LLVM's googletest targets (llvm_gtest
  # and llvm_gtest_main), which downstream projects like clvk rely on for their
  # test suites. Add them with EXCLUDE_FROM_ALL so they remain available without
  # being built by default.
  if (NOT TARGET llvm_gtest AND EXISTS ${CLSPV_LLVM_SOURCE_DIR}/../third-party/unittest)
    set(LLVM_SOURCE_DIR ${CLSPV_LLVM_SOURCE_DIR})
    set(LLVM_BINARY_DIR ${CLSPV_LLVM_BINARY_DIR})
    include(AddLLVM)
    add_subdirectory(${CLSPV_LLVM_SOURCE_DIR}/../third-party/unittest
                     ${CLSPV_LLVM_BINARY_DIR}/third-party/unittest
                     EXCLUDE_FROM_ALL)
  endif()
endif()

set(CLSPV_BINARY_DIR ${CMAKE_CURRENT_BINARY_DIR})

set(CLSPV_INCLUDE_DIRS ${CMAKE_CURRENT_SOURCE_DIR}/include
  ${CLSPV_BINARY_DIR}/include
)

set(SPIRV_HEADERS_INCLUDE_DIRS
  ${SPIRV_HEADERS_SOURCE_DIR}/include/
)

set(LLVM_SOURCE_DIR ${CLSPV_LLVM_SOURCE_DIR})
set(LLVM_BINARY_DIR ${CLSPV_LLVM_BINARY_DIR})
set(LLVM_INCLUDE_DIRS
  ${LLVM_SOURCE_DIR}/include
  ${CLSPV_LLVM_BINARY_DIR}/include
)

set(CLANG_SOURCE_DIR ${CLSPV_CLANG_SOURCE_DIR})
set(CLANG_INCLUDE_DIRS
  ${CLANG_SOURCE_DIR}/include
  ${CLSPV_LLVM_BINARY_DIR}/tools/clang/include
)

if(NOT WIN32)
  # Disable RTTI and exceptions (to match LLVM)
  set(CMAKE_CXX_FLAGS "${CMAKE_CXX_FLAGS} -fno-rtti -fno-exceptions")
endif()

if(${CMAKE_CXX_COMPILER_ID} MATCHES "GNU|Clang")
  set(CMAKE_CXX_FLAGS "${CMAKE_CXX_FLAGS} -Werror=unused-variable -Werror=switch")
endif()

# Bring in our cmake folder
add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/cmake)

# Bring in our lib folder
add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/lib)

# Bring in our tools folder
add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/tools)

if (NOT ANDROID)
  option(CLSPV_BUILD_TESTS "Enable the build of clspv tests" ON)
  if (CLSPV_BUILD_TESTS)
    # Bring in our test folder
    add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/test)
  endif()
endif()
