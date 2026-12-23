# the minimum version of CMake.
cmake_minimum_required(VERSION 3.5.0)
project(entry)

# 开启编译命令导出
# 这会让 CMake 在构建目录下生成 compile_commands.json
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)