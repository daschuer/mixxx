# Run the packaged AppImage once so ctest can check its output against the
# regular expressions set in packaging/appimage/appimage.cmake.  Registered
# there and run by the AppImage workflow preset after cpack.  Without an
# AppImage (for example when the tests are run from an IDE before packaging)
# the test reports a skip.

include("${CMAKE_CURRENT_LIST_DIR}/find_appimage.cmake")
if(NOT APPIMAGE OR NOT EXISTS "${APPIMAGE}")
  message("No AppImage found in ${APPIMAGE_BINARY_DIR}, skipping")
  return()
endif()
message("Running ${APPIMAGE} --version")
execute_process(
  COMMAND
    ${CMAKE_COMMAND} -E env APPIMAGE_EXTRACT_AND_RUN=1 "${APPIMAGE}" --version
  OUTPUT_VARIABLE appimage_output
  ERROR_VARIABLE appimage_error
  TIMEOUT 60
)
message("${appimage_output}${appimage_error}")
