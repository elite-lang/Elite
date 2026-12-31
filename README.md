Elite
=================

[Elite 语言与编译体系设计草案（0.3 合并讨论稿）](doc/Elite-design.md)

[专题 01–07、子系统设计与对照实验](doc/design/README.md)

[历次助手回复原文（按时间顺序）](doc/Elite-replies.md)

## Build and test

Use CMake 3.20 or newer and a C++20 compiler. With testing enabled (the
default), CMake uses Git to fetch a pinned revision of ZeroErr.

```sh
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build --config Release
ctest --test-dir build -C Release --output-on-failure
```

Configure with `-DBUILD_TESTING=OFF` to skip tests and the ZeroErr download.
