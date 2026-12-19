cmake_minimum_required(VERSION 3.15)
project(quest_bridge_driver LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded")

set(OPENVR_HEADERS "" CACHE PATH "Папка с openvr_driver.h (openvr/headers)")
if(NOT OPENVR_HEADERS)
  message(FATAL_ERROR "Укажите -DOPENVR_HEADERS=<путь к openvr/headers>")
endif()

add_library(driver_quest_bridge SHARED src/driver.cpp)
target_include_directories(driver_quest_bridge PRIVATE ${OPENVR_HEADERS})
target_link_libraries(driver_quest_bridge PRIVATE ws2_32)
set_target_properties(driver_quest_bridge PROPERTIES PREFIX "")
