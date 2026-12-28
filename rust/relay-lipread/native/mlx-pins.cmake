# What the MLX build downloads, pinned by commit or SHA-256. MLX names the same
# versions by tag or bare URL; the first declaration of a name wins, and the
# `cmake` script here has this file read before any of MLX's. The fifth
# download, gguflib, is already pinned by commit in MLX. The versions belong to
# mlx-sys 0.7.0: check them again when mlx-rs changes, along with
# THIRD_PARTY_NOTICES.md.
include(FetchContent)
cmake_policy(SET CMP0135 NEW)

# v0.32.2
FetchContent_Declare(
  mlx
  GIT_REPOSITORY https://github.com/ml-explore/mlx.git
  GIT_TAG 1f8e74e3f12f31365464a6867c6579f0e9b29d85)
# 12.1.0
FetchContent_Declare(
  fmt
  GIT_REPOSITORY https://github.com/fmtlib/fmt.git
  GIT_TAG 407c905e45ad75fc29bf0f9bb7c5c2fd3475976f
  EXCLUDE_FROM_ALL)
FetchContent_Declare(
  json
  URL https://github.com/nlohmann/json/releases/download/v3.11.3/json.tar.xz
  URL_HASH SHA256=d6c65aca6b1ed68e7a182f4757257b107ae403032760ed6ef121c9d55e81757d)
FetchContent_Declare(
  metal_cpp
  URL https://developer.apple.com/metal/cpp/files/metal-cpp_26.zip
  URL_HASH SHA256=4df3c078b9aadcb516212e9cb03004cbc5ce9a3e9c068fa3144d021db585a3a4)
