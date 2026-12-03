# Check the packaged AppImage against the glibc 2.28 floor.  Registered by
# packaging/appimage/appimage.cmake and run by the AppImage workflow preset
# after cpack.  Without an AppImage (for example when the tests are run from an
# IDE before packaging) the test reports a skip.

include("${CMAKE_CURRENT_LIST_DIR}/find_appimage.cmake")
if(NOT APPIMAGE OR NOT EXISTS "${APPIMAGE}")
  message("No AppImage found in ${APPIMAGE_BINARY_DIR}, skipping")
  return()
endif()
message("Checking ${APPIMAGE}")
execute_process(
  COMMAND "${PYTHON_EXECUTABLE}" "${CHECK_SCRIPT}" "${APPIMAGE}"
  RESULT_VARIABLE appimage_check_result
)
if(NOT appimage_check_result EQUAL 0)
  message(
    FATAL_ERROR
    "AppImage floor-deps check failed (${appimage_check_result})"
  )
endif()
