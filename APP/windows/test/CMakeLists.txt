# 直接编译运行器中的保存代码，保留真实 Windows 文件句柄、线程池和平台回复。
# 只替换需要人工操作的目录选择对话框，测试不接触用户的下载目录。
# 只在可执行目标上排除默认构建，保证 Visual Studio 解决方案仍能找到测试目标。
add_executable(attachment_download_test EXCLUDE_FROM_ALL
  "attachment_download_test.cpp"
  "../runner/attachment_download.cpp"
  "../runner/utils.cpp"
)
apply_standard_settings(attachment_download_test)
target_compile_options(attachment_download_test PRIVATE /utf-8)
target_compile_definitions(attachment_download_test PRIVATE NOMINMAX)
target_include_directories(attachment_download_test PRIVATE "../runner")
target_link_libraries(attachment_download_test PRIVATE flutter_wrapper_app shell32 ole32)

# 把引擎放入单独的测试目录，避免依赖本机 PATH 或污染发行目录。
add_custom_target(check_attachment_download
  COMMAND ${CMAKE_COMMAND} -E copy_if_different
    "${FLUTTER_LIBRARY}" "$<TARGET_FILE_DIR:attachment_download_test>"
  COMMAND "$<TARGET_FILE:attachment_download_test>"
  DEPENDS attachment_download_test
  VERBATIM
)
