cmake_minimum_required(VERSION 3.22)
project(auralis_core_jni C)

# Supply the absolute path of the packaged core for the active Android ABI.
if(NOT EXISTS "${AURALIS_CORE_LIBRARY}")
  message(FATAL_ERROR "Set AURALIS_CORE_LIBRARY to the matching libauralis_core.so")
endif()
add_library(auralis_core SHARED IMPORTED)
set_target_properties(auralis_core PROPERTIES IMPORTED_LOCATION "${AURALIS_CORE_LIBRARY}" IMPORTED_NO_SONAME TRUE)
add_library(auralis_core_jni SHARED core_jni.c)
target_include_directories(auralis_core_jni PRIVATE ../../core/include)
target_link_libraries(auralis_core_jni PRIVATE auralis_core)
target_link_options(auralis_core_jni PRIVATE "-Wl,-z,max-page-size=16384")
set_target_properties(auralis_core_jni PROPERTIES C_STANDARD 11 C_STANDARD_REQUIRED ON)
