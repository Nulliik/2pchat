# The speech recognizer: a library built from pinned source, and its models.
find_program(PREVIEW_PYTHON NAMES python python3 REQUIRED)
find_program(PREVIEW_CARGO NAMES cargo HINTS "$ENV{USERPROFILE}/.cargo/bin" REQUIRED)
get_filename_component(PREVIEW_CARGO_DIR "${PREVIEW_CARGO}" DIRECTORY)
set(VOICE_ASR_TOOL "${CMAKE_CURRENT_LIST_DIR}/../tool")
set(VOICE_ASR_DIR "${CMAKE_BINARY_DIR}/voice_asr")
set(VOICE_ASR_DLL "${VOICE_ASR_DIR}/tinyasr.dll")

add_custom_command(
  OUTPUT "${VOICE_ASR_DLL}"
  COMMAND "${CMAKE_COMMAND}" -E env "PATH=${PREVIEW_CARGO_DIR};$ENV{PATH}"
    "${PREVIEW_PYTHON}" "${VOICE_ASR_TOOL}/build_tinyasr.py" windows "${VOICE_ASR_DIR}"
  DEPENDS
    "${VOICE_ASR_TOOL}/build_tinyasr.py"
    "${VOICE_ASR_TOOL}/tinyasr.sha256"
    "${CMAKE_CURRENT_LIST_DIR}/../../../2pchatGO/android/core-go/pkg/engine/speech_models.json"
  VERBATIM
)
add_custom_target(voice_asr DEPENDS "${VOICE_ASR_DLL}")
add_dependencies(${BINARY_NAME} voice_asr)
target_include_directories(${BINARY_NAME} PRIVATE "${VOICE_ASR_DIR}/include")
target_link_libraries(${BINARY_NAME} PRIVATE "${VOICE_ASR_DIR}/tinyasr.lib")
install(FILES "${VOICE_ASR_DLL}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
install(DIRECTORY "${VOICE_ASR_DIR}/asr" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)
