# Flutter loads this directory through its plugin symlink. Keep all .NET
# intermediates in the app build tree, even when the pub cache is read-only.
if(FLUTTER_TARGET_PLATFORM MATCHES "arm64" OR CMAKE_GENERATOR_PLATFORM MATCHES "[Aa][Rr][Mm]64" OR CMAKE_SYSTEM_PROCESSOR MATCHES "^(arm64|aarch64)$")
  message(FATAL_ERROR "HaishinKit desktop currently requires an x64 target")
endif()
set(HAISHINKIT_PREBUILT "$ENV{HAISHINKIT_PREBUILT}" CACHE STRING
    "Absolute path to a trusted HaishinKitFFI binary built from this checkout")
if(HAISHINKIT_PREBUILT)
  get_filename_component(hk_file "${HAISHINKIT_PREBUILT}" NAME)
  if(NOT IS_ABSOLUTE "${HAISHINKIT_PREBUILT}" OR
     NOT hk_file STREQUAL "HaishinKitFFI.${hk_extension}" OR IS_DIRECTORY "${HAISHINKIT_PREBUILT}")
    message(FATAL_ERROR "Expected an absolute path to HaishinKitFFI.${hk_extension} for ${hk_rid}")
  endif()
  set(hk_library "${CMAKE_CURRENT_BINARY_DIR}/prebuilt/${hk_file}")
  configure_file("${HAISHINKIT_PREBUILT}" "${hk_library}" COPYONLY)
else()
  find_program(hk_dotnet dotnet)
  if(NOT hk_dotnet)
    message(FATAL_ERROR "Install the .NET 10 SDK and Native AOT build tools or set HAISHINKIT_PREBUILT")
  endif()
  set(hk_src "${CMAKE_CURRENT_LIST_DIR}/haishin_kit")
  set(hk_out "${CMAKE_CURRENT_BINARY_DIR}/publish")
  set(hk_library "${hk_out}/HaishinKitFFI.${hk_extension}")
  file(GLOB hk_sources CONFIGURE_DEPENDS "${hk_src}/*.cs" "${hk_src}/*.csproj")
  add_custom_command(
    OUTPUT "${hk_library}"
    COMMAND "${hk_dotnet}" publish "${hk_src}/HaishinKitFFI.csproj"
            -c Release -r ${hk_rid} -o "${hk_out}"
            --artifacts-path "${CMAKE_CURRENT_BINARY_DIR}/artifacts"
    DEPENDS ${hk_sources}
    VERBATIM
  )
endif()
add_custom_target(haishin_kit_native ALL DEPENDS "${hk_library}")

# Opt in per application. Only stage the libraries explicitly selected by
# the distributor. Copy the contents of symlinks under the requested ABI name.
set(HAISHINKIT_RUNTIME_LIBRARIES "$ENV{HAISHINKIT_RUNTIME_LIBRARIES}" CACHE STRING
    "Semicolon-separated absolute library paths for the target architecture")
set(hk_bundle "${hk_library}")
foreach(hk_dependency IN LISTS HAISHINKIT_RUNTIME_LIBRARIES)
  get_filename_component(hk_name "${hk_dependency}" NAME)
  if(NOT IS_ABSOLUTE "${hk_dependency}" OR NOT EXISTS "${hk_dependency}" OR IS_DIRECTORY "${hk_dependency}")
    message(FATAL_ERROR "Expected an absolute runtime library path: ${hk_dependency}")
  endif()
  if((WIN32 AND NOT hk_name MATCHES "\\.[dD][lL][lL]$") OR
     (NOT WIN32 AND NOT hk_name MATCHES "\\.so(\\.[0-9]+)*$"))
    message(FATAL_ERROR "Invalid runtime library for ${hk_rid}: ${hk_name}")
  endif()
  string(TOLOWER "${hk_name}" hk_key)
  if(hk_key MATCHES "^haishinkitffi\\." OR hk_key IN_LIST hk_names)
    message(FATAL_ERROR "Duplicate library in HaishinKit bundle: ${hk_name}")
  endif()
  list(APPEND hk_names "${hk_key}")
  set(hk_staged "${CMAKE_CURRENT_BINARY_DIR}/runtime/${hk_name}")
  configure_file("${hk_dependency}" "${hk_staged}" COPYONLY)
  list(APPEND hk_bundle "${hk_staged}")
endforeach()
set(HAISHINKIT_NOTICES "$ENV{HAISHINKIT_NOTICES}" CACHE STRING
    "Absolute path to the application's third-party notices for HaishinKit")
if(HAISHINKIT_NOTICES)
  if(NOT IS_ABSOLUTE "${HAISHINKIT_NOTICES}" OR IS_DIRECTORY "${HAISHINKIT_NOTICES}")
    message(FATAL_ERROR "HAISHINKIT_NOTICES must be an absolute file path")
  endif()
  set(hk_notice "${CMAKE_CURRENT_BINARY_DIR}/runtime/HaishinKit-NOTICES.txt")
  configure_file("${HAISHINKIT_NOTICES}" "${hk_notice}" COPYONLY)
  list(APPEND hk_bundle "${hk_notice}")
endif()
if(NOT CMAKE_CURRENT_SOURCE_DIR STREQUAL CMAKE_SOURCE_DIR)
  set(haishin_kit_bundled_libraries "${hk_bundle}" PARENT_SCOPE)
endif()
