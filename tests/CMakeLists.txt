# What scripts/fetch-pdfium.sh puts into third_party is compiled into the PDF
# library, so the script is tested here rather than trusted: every case is a set
# of files that has to be refused, made by the test itself, against a host on
# 127.0.0.1. It needs no checkout, no Qt, no compiler and no network.
add_test(NAME fetch-verification COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/fetch-verification.sh)
set_tests_properties(fetch-verification PROPERTIES TIMEOUT 900)
