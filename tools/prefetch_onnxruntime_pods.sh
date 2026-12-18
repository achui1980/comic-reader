#!/usr/bin/env bash
# 预组装 macOS / iOS 构建所需的本地 onnxruntime-c 与 onnxruntime-objc CocoaPods。
#
# 为什么需要这个脚本：
#   flutter_onnxruntime 1.10.0 在 CocoaPods 模式下依赖 onnxruntime-objc (= 1.23.0)
#   和 onnxruntime-c (= 1.23.0)。上游 trunk podspec 指向的下载域名
#   https://download.onnxruntime.ai/ 因微软旧版 Azure CDN 退役出现证书域名不匹配
#   (curl error 60) 且返回 404（详见 microsoft/onnxruntime#34408），导致所有新机器
#   和 GitHub Actions 的 `pod install` 直接失败。
#
#   flutter_onnxruntime 官方维护者在 GitHub Release:
#     https://github.com/masicai/onnxruntime-swift-package-manager/releases/tag/1.23.1
#   托管了从官方 pod-archive-onnxruntime-c-1.23.0.zip 重打包的静态库 xcframework
#   以及完全一致的 v1.23.0 objectivec 绑定源码。本脚本下载并校验 SHA256 后，在
#   native_libs/onnxruntime_pods/ 下生成可直接通过 `:path =>` 引用的本地 Pod。
#
# 用法:
#   bash tools/prefetch_onnxruntime_pods.sh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$REPO_ROOT/native_libs/onnxruntime_pods"
ORT_VERSION="1.23.0"
SPM_TAG="1.23.1"

LIBS_URL="https://github.com/masicai/onnxruntime-swift-package-manager/releases/download/${SPM_TAG}/onnxruntime-libs-${ORT_VERSION}.zip"
LIBS_SHA256="4bd86356e2d5aab1b8ece609bb9caa63161a6d79d21244da007f9fda6830ff3b"

SRC_URL="https://github.com/masicai/onnxruntime-swift-package-manager/archive/refs/tags/${SPM_TAG}.tar.gz"
SRC_SHA256="dfe42af79ff02bc2ca6041f082cd651367c6850fce84765123e4e5fff250acfd"

STAMP_FILE="$OUT_DIR/.ready-${ORT_VERSION}-${SPM_TAG}"
if [ -f "$STAMP_FILE" ] \
  && [ -f "$OUT_DIR/onnxruntime-c/onnxruntime-c.podspec.json" ] \
  && [ -f "$OUT_DIR/onnxruntime-objc/onnxruntime-objc.podspec.json" ]; then
  echo "[ok]   onnxruntime local pods (${ORT_VERSION}) already prepared"
  exit 0
fi

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

download_verified() {
  local url="$1"
  local expected_sha="$2"
  local dest="$3"
  local label="$4"

  echo "[get]  $label"
  curl -fL --retry 6 --retry-delay 2 --retry-all-errors --connect-timeout 20 \
    -o "$dest" "$url"
  local actual_sha
  actual_sha="$(sha256_file "$dest")"
  if [ "$actual_sha" != "$expected_sha" ]; then
    echo "ERROR: sha256 mismatch for $label: got $actual_sha, want $expected_sha" >&2
    exit 1
  fi
}

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

download_verified "$LIBS_URL" "$LIBS_SHA256" "$WORK_DIR/ort-libs.zip" "onnxruntime-libs-${ORT_VERSION}.zip"
download_verified "$SRC_URL"  "$SRC_SHA256"  "$WORK_DIR/ort-src.tar.gz" "onnxruntime-swift-package-manager-${SPM_TAG}.tar.gz"

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/onnxruntime-c/Headers" "$OUT_DIR/onnxruntime-objc"

unzip -q "$WORK_DIR/ort-libs.zip" -d "$WORK_DIR/libs"
SRC_XCF="$WORK_DIR/libs/onnxruntime.xcframework"
# CocoaPods 对 library 格式 xcframework 会取第一个 slice 的库名生成 -l<name>，
# 因此三个 slice 的静态库文件名必须统一为 libonnxruntime.a。
mv "$SRC_XCF/ios-arm64/libonnxruntime-ios.a" "$SRC_XCF/ios-arm64/libonnxruntime.a"
mv "$SRC_XCF/ios-arm64_x86_64-simulator/libonnxruntime-sim.a" "$SRC_XCF/ios-arm64_x86_64-simulator/libonnxruntime.a"
mv "$SRC_XCF/macos-arm64_x86_64/libonnxruntime-macos.a" "$SRC_XCF/macos-arm64_x86_64/libonnxruntime.a"
sed -i.bak \
  -e 's/libonnxruntime-ios\.a/libonnxruntime.a/g' \
  -e 's/libonnxruntime-sim\.a/libonnxruntime.a/g' \
  -e 's/libonnxruntime-macos\.a/libonnxruntime.a/g' \
  "$SRC_XCF/Info.plist"
rm -f "$SRC_XCF/Info.plist.bak"

cp -R "$SRC_XCF" "$OUT_DIR/onnxruntime-c/"
cp "$WORK_DIR/libs/LICENSE" "$OUT_DIR/onnxruntime-c/LICENSE"
cp "$SRC_XCF/macos-arm64_x86_64/Headers/onnxruntime/"*.h \
  "$OUT_DIR/onnxruntime-c/Headers/"

cat > "$OUT_DIR/onnxruntime-c/onnxruntime-c.podspec.json" <<EOF
{
  "name": "onnxruntime-c",
  "version": "${ORT_VERSION}",
  "authors": {
    "ONNX Runtime": "onnxruntime@microsoft.com"
  },
  "license": {
    "type": "MIT",
    "file": "LICENSE"
  },
  "homepage": "https://github.com/microsoft/onnxruntime",
  "source": {
    "http": "https://github.com/masicai/onnxruntime-swift-package-manager/releases/download/${SPM_TAG}/onnxruntime-libs-${ORT_VERSION}.zip"
  },
  "summary": "ONNX Runtime C/C++ Pod",
  "description": "A pod for the ONNX Runtime C/C++ library.",
  "platforms": {
    "ios": "15.1",
    "osx": "13.4"
  },
  "vendored_frameworks": "onnxruntime.xcframework",
  "static_framework": true,
  "weak_frameworks": [
    "CoreML"
  ],
  "source_files": "Headers/*.h",
  "preserve_paths": "LICENSE",
  "libraries": "c++",
  "pod_target_xcconfig": {
    "OTHER_CPLUSPLUSFLAGS": "-fvisibility=hidden -fvisibility-inlines-hidden"
  }
}
EOF

tar -xzf "$WORK_DIR/ort-src.tar.gz" -C "$WORK_DIR"
SRC_EXTRACTED="$WORK_DIR/onnxruntime-swift-package-manager-${SPM_TAG}"
cp -R "$SRC_EXTRACTED/objectivec" "$OUT_DIR/onnxruntime-objc/objectivec"
cp "$SRC_EXTRACTED/LICENSE" "$OUT_DIR/onnxruntime-objc/LICENSE"

cat > "$OUT_DIR/onnxruntime-objc/onnxruntime-objc.podspec.json" <<EOF
{
  "name": "onnxruntime-objc",
  "version": "${ORT_VERSION}",
  "summary": "ONNX Runtime Objective-C Pod",
  "description": "A pod for the ONNX Runtime Objective-C API.",
  "homepage": "https://github.com/microsoft/onnxruntime",
  "license": {
    "type": "MIT",
    "file": "LICENSE"
  },
  "authors": {
    "ONNX Runtime": "onnxruntime@microsoft.com"
  },
  "source": {
    "http": "https://github.com/masicai/onnxruntime-swift-package-manager/archive/refs/tags/${SPM_TAG}.tar.gz"
  },
  "platforms": {
    "ios": "15.1",
    "osx": "13.4"
  },
  "preserve_paths": [
    "LICENSE"
  ],
  "default_subspecs": "Core",
  "static_framework": true,
  "subspecs": [
    {
      "name": "Core",
      "dependencies": {
        "onnxruntime-c": [
          "${ORT_VERSION}"
        ]
      },
      "requires_arc": true,
      "compiler_flags": [
        "-std=c++17",
        "-fobjc-arc-exceptions",
        "-Wall",
        "-Wextra",
        "-Werror"
      ],
      "pod_target_xcconfig": {
        "HEADER_SEARCH_PATHS": "\"\${PODS_TARGET_SRCROOT}/objectivec\"",
        "OTHER_CPLUSPLUSFLAGS": "-fvisibility=hidden -fvisibility-inlines-hidden"
      },
      "public_header_files": [
        "objectivec/include/onnxruntime.h",
        "objectivec/include/ort_coreml_execution_provider.h",
        "objectivec/include/ort_enums.h",
        "objectivec/include/ort_value.h",
        "objectivec/include/ort_custom_op_registration.h",
        "objectivec/include/ort_session.h",
        "objectivec/include/ort_xnnpack_execution_provider.h",
        "objectivec/include/ort_env.h"
      ],
      "source_files": [
        "objectivec/include/onnxruntime.h",
        "objectivec/ort_value_internal.h",
        "objectivec/ort_env_internal.h",
        "objectivec/ort_enums.mm",
        "objectivec/include/ort_custom_op_registration.h",
        "objectivec/assert_arc_enabled.mm",
        "objectivec/ort_value.mm",
        "objectivec/ort_enums_internal.h",
        "objectivec/cxx_utils.h",
        "objectivec/include/ort_coreml_execution_provider.h",
        "objectivec/ort_xnnpack_execution_provider.mm",
        "objectivec/include/ort_session.h",
        "objectivec/ort_session.mm",
        "objectivec/ort_env.mm",
        "objectivec/include/ort_env.h",
        "objectivec/error_utils.h",
        "objectivec/include/ort_value.h",
        "objectivec/include/ort_xnnpack_execution_provider.h",
        "objectivec/cxx_api.h",
        "objectivec/ort_coreml_execution_provider.mm",
        "objectivec/include/ort_enums.h",
        "objectivec/ort_session_internal.h",
        "objectivec/cxx_utils.mm",
        "objectivec/error_utils.mm"
      ]
    }
  ]
}
EOF

touch "$STAMP_FILE"
echo "[done] onnxruntime local pods ready in $OUT_DIR"
