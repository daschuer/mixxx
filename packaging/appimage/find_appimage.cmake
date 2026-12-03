# Locate the packaged AppImage for the artifact checks. APPIMAGE_PATH selects a
# specific artifact; otherwise the newest AppImage in the build directory is
# used. The build directory may hold artifacts from earlier builds, but the
# workflow preset produces the package before these tests run.

if(DEFINED ENV{APPIMAGE_PATH})
  set(APPIMAGE "$ENV{APPIMAGE_PATH}")
else()
  file(GLOB appimages "${APPIMAGE_BINARY_DIR}/*.AppImage")
  set(APPIMAGE "")
  foreach(candidate IN LISTS appimages)
    if(NOT APPIMAGE)
      set(APPIMAGE "${candidate}")
    else()
      file(TIMESTAMP "${candidate}" candidate_time "%s")
      file(TIMESTAMP "${APPIMAGE}" appimage_time "%s")
      if(candidate_time GREATER appimage_time)
        set(APPIMAGE "${candidate}")
      endif()
    endif()
  endforeach()
endif()
