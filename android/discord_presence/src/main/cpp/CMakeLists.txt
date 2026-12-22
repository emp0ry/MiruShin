cmake_minimum_required(VERSION 3.22.1)
project(mirushin_discord LANGUAGES CXX)

find_package(discord_partner_sdk REQUIRED CONFIG)

add_library(mirushin_discord SHARED
  jni.cpp
  "${MIRUSHIN_DISCORD_ROOT}/discord_presence.cpp")
target_compile_features(mirushin_discord PRIVATE cxx_std_20)
target_compile_options(mirushin_discord PRIVATE -fvisibility=hidden)
target_include_directories(mirushin_discord PRIVATE "${MIRUSHIN_DISCORD_ROOT}")
target_link_libraries(mirushin_discord PRIVATE
  discord_partner_sdk::discord_partner_sdk log)

if(ANDROID_ABI MATCHES "64")
  target_link_options(mirushin_discord PRIVATE -Wl,-z,max-page-size=16384)
endif()
