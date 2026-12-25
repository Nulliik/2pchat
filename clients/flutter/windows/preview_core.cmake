if(NOT CMAKE_VS_PLATFORM_NAME STREQUAL "x64")
  message(FATAL_ERROR "The 2PChat Preview Go DLL requires the Windows x64 target.")
endif()

find_program(PREVIEW_GO NAMES go REQUIRED)
find_program(PREVIEW_CC NAMES x86_64-w64-mingw32-gcc gcc REQUIRED)
set(PREVIEW_CORE "${CMAKE_CURRENT_LIST_DIR}/../../../2pchatGO/android/core-go")
set(PREVIEW_DLL "${CMAKE_CURRENT_BINARY_DIR}/$<CONFIG>/native/2pchat_preview.dll")
set(PREVIEW_MESH "${CMAKE_CURRENT_LIST_DIR}/mesh_go")
set(PREVIEW_UPDATE_EXE "${CMAKE_CURRENT_BINARY_DIR}/$<CONFIG>/native/2pchat_update.exe")
set(PREVIEW_MESH_EXE "${CMAKE_CURRENT_BINARY_DIR}/$<CONFIG>/native/2pchat_mesh.exe")

add_custom_target(preview_core
  COMMAND "${CMAKE_COMMAND}" -E make_directory
    "${CMAKE_CURRENT_BINARY_DIR}/$<CONFIG>/native"
  COMMAND "${CMAKE_COMMAND}" -E env
    "GOOS=windows" "GOARCH=amd64" "CGO_ENABLED=1" "CC=${PREVIEW_CC}"
    "${PREVIEW_GO}" build -buildmode=c-shared -trimpath
      -o "${PREVIEW_DLL}" ./cmd/2pchat-flutter
  COMMAND "${CMAKE_COMMAND}" -E env
    "GOOS=windows" "GOARCH=amd64" "CGO_ENABLED=0"
    "${PREVIEW_GO}" -C "${PREVIEW_MESH}" build -mod=readonly -trimpath
      -o "${PREVIEW_MESH_EXE}" .
  COMMAND "${CMAKE_COMMAND}" -E env
    "GOOS=windows" "GOARCH=amd64" "CGO_ENABLED=0"
    "${PREVIEW_GO}" build -trimpath "-ldflags=-H windowsgui"
      -o "${PREVIEW_UPDATE_EXE}" ./cmd/2pchat-update
  BYPRODUCTS "${PREVIEW_DLL}" "${PREVIEW_MESH_EXE}" "${PREVIEW_UPDATE_EXE}"
  WORKING_DIRECTORY "${PREVIEW_CORE}"
  VERBATIM
)
add_dependencies(${BINARY_NAME} preview_core)
install(FILES "${PREVIEW_DLL}" "${PREVIEW_MESH_EXE}" "${PREVIEW_UPDATE_EXE}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)
