cmake_minimum_required(VERSION 3.16)

project(pokebot_cartool LANGUAGES C)

# Use a local Operator SDK checkout when one is provided explicitly (useful for
# offline builds or testing SDK changes). Otherwise fetch the pinned upstream
# revision from GitHub.
if(NOT DEFINED OPSDK_DIR)
  set(OPSDK_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../operator-sdk-c")
endif()

if(EXISTS "${OPSDK_DIR}/CMakeLists.txt")
  add_subdirectory("${OPSDK_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/operator-sdk-c" EXCLUDE_FROM_ALL)
else()
  include(FetchContent)
  FetchContent_Declare(
    operator_sdk_c
    GIT_REPOSITORY https://github.com/epilogue-co/operator-sdk-c.git
    GIT_TAG 42a4873deb85e99355cfc580c805cbc7b4608e52
  )
  FetchContent_MakeAvailable(operator_sdk_c)
endif()

add_executable(cartool cartool.c)
target_link_libraries(cartool PRIVATE opsdk::opsdk)
target_include_directories(cartool PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
target_compile_features(cartool PRIVATE c_std_99)
set_target_properties(cartool PROPERTIES C_STANDARD 99 C_STANDARD_REQUIRED ON C_EXTENSIONS OFF)
target_compile_definitions(cartool PRIVATE
  _DEFAULT_SOURCE _DARWIN_C_SOURCE _CRT_SECURE_NO_WARNINGS WIN32_LEAN_AND_MEAN)

if(MSVC)
  target_compile_options(cartool PRIVATE /W4 /wd4204 /wd4221)
else()
  target_compile_options(cartool PRIVATE -Wall -Wextra -Wpedantic -Wshadow -Wconversion -Wstrict-prototypes)
endif()
