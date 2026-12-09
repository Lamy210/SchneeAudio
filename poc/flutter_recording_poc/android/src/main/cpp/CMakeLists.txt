cmake_minimum_required(VERSION 3.22.1)
project(schnee_poc_ring)
add_library(schnee_poc_ring SHARED ring.c jni_bridge.c)
target_include_directories(schnee_poc_ring PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
