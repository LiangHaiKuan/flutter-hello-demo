#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""云端构建前注入 Android 构建参数：发布签名 + R8 收缩 + ABI 过滤。

背景：本仓库不带 android/ 目录，每次由 `flutter create` 现场生成骨架，
模板里 release 用的是每次 CI 随机生成的 debug 签名（覆盖安装必失败），
且默认把 x86 / x86_64 也打进包里（真机根本用不上，白占体积）。

这里一次性做四件事：
  1. 注入固定的发布签名（默认 ci/ble-release.jks）；
  2. 打开 minify（R8）+ shrinkResources，挂 ci/proguard-rules.pro；
  3. 在 defaultConfig 里写死 ABI：只留 armeabi-v7a + arm64-v8a
     （真机就这两种；x86/x86_64 是给模拟器的，直接不要）；
  4. 注入后逐项校验，缺一项就报错退出，绝不悄悄产出半成品。

用法：
  python3 ci/inject_android.py
  python3 ci/inject_android.py --keystore ci/debug.keystore --alias androiddebugkey \
      --store-pass android --key-pass android
  python3 ci/inject_android.py --no-minify        # 只做签名 + ABI 过滤
  python3 ci/inject_android.py --abis arm64-v8a   # 只出 64 位单架构

同时兼容 build.gradle.kts（新模板）和 build.gradle（旧模板）。
"""

import argparse
import os
import re
import shutil
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
APP_DIR = os.path.join(ROOT, "android", "app")
KTS = os.path.join(APP_DIR, "build.gradle.kts")
GRADLE = os.path.join(APP_DIR, "build.gradle")
PROGUARD_SRC = os.path.join(ROOT, "ci", "proguard-rules.pro")
PROGUARD_DST = os.path.join(APP_DIR, "proguard-rules.pro")
MANIFEST = os.path.join(APP_DIR, "src", "main", "AndroidManifest.xml")

# 蓝牙权限：Android 12+ 走 SCAN/CONNECT（声明 neverForLocation 就不需要定位），
# Android 11 及以下仍要 BLUETOOTH + BLUETOOTH_ADMIN + 定位，否则扫不到设备。
BLE_MANIFEST_BLOCK = """
    <!-- ===== 蓝牙（SN 烧录必需）===== -->
    <uses-permission android:name="android.permission.BLUETOOTH_SCAN"
        android:usesPermissionFlags="neverForLocation"
        tools:targetApi="s" />
    <uses-permission android:name="android.permission.BLUETOOTH_CONNECT"
        tools:targetApi="s" />
    <uses-permission android:name="android.permission.BLUETOOTH"
        android:maxSdkVersion="30" />
    <uses-permission android:name="android.permission.BLUETOOTH_ADMIN"
        android:maxSdkVersion="30" />
    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"
        android:maxSdkVersion="30" />
    <!-- ===== 相机（单个号码烧录里扫码填 SN）===== -->
    <uses-permission android:name="android.permission.CAMERA" />
    <uses-feature android:name="android.hardware.camera"
        android:required="false" />
    <uses-feature android:name="android.hardware.camera.flash"
        android:required="false" />
    <uses-feature android:name="android.hardware.bluetooth_le"
        android:required="true" />
"""


def fail(msg):
    print("!! " + msg)
    sys.exit(1)


# ---------------------------------------------------------------- 签名
def signing_block(kts, args):
    # Gradle 的 file(...) 以 android/app 为基准目录，仓库根目录要往上两级
    store = "../../" + args.keystore.replace("\\", "/")
    if kts:
        return (
            '    signingConfigs {\n'
            '        create("release") {\n'
            '            storeFile = file("%s")\n'
            '            storePassword = "%s"\n'
            '            keyAlias = "%s"\n'
            '            keyPassword = "%s"\n'
            '        }\n'
            '    }\n\n'
        ) % (store, args.store_pass, args.alias, args.key_pass)
    return (
        "    signingConfigs {\n"
        "        release {\n"
        '            storeFile file("%s")\n'
        '            storePassword "%s"\n'
        '            keyAlias "%s"\n'
        '            keyPassword "%s"\n'
        "        }\n"
        "    }\n\n"
    ) % (store, args.store_pass, args.alias, args.key_pass)


def release_body(kts, minify):
    if kts:
        body = 'signingConfig = signingConfigs.getByName("release")'
        if minify:
            body += (
                "\n            isMinifyEnabled = true"
                "\n            isShrinkResources = true"
                '\n            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), '
                '"proguard-rules.pro")'
            )
        return body
    body = "signingConfig signingConfigs.release"
    if minify:
        body += (
            "\n            minifyEnabled true"
            "\n            shrinkResources true"
            "\n            proguardFiles getDefaultProguardFile('proguard-android-optimize.txt'), "
            "'proguard-rules.pro'"
        )
    return body


# ---------------------------------------------------------------- ABI
def abi_block(kts, abis):
    joined = ", ".join('"%s"' % a for a in abis)
    if kts:
        return (
            '        ndk {\n'
            '            abiFilters += listOf(%s)\n'
            '        }\n'
        ) % joined
    joined_g = ", ".join("'%s'" % a for a in abis)
    return (
        "        ndk {\n"
        "            abiFilters %s\n"
        "        }\n"
    ) % joined_g


# ---------------------------------------------------------------- 注入
def insert_after(src, pattern, block, label):
    m = re.search(pattern, src, re.M)
    if not m:
        fail("找不到 %s，模板变了" % label)
    return src[: m.end()] + "\n" + block + src[m.end():]


def inject(kts, args):
    path = KTS if kts else GRADLE
    src = open(path, encoding="utf-8").read()

    # 1) 签名配置
    if "signingConfigs.release" in src or 'signingConfigs.create("release")' in src \
            or 'create("release")' in src:
        print("签名配置已存在，跳过")
    else:
        src = insert_after(src, r"^android\s*\{\s*$", signing_block(kts, args), "android {")

    # 2) release buildType
    old = 'signingConfig = signingConfigs.getByName("debug")' if kts \
        else "signingConfig signingConfigs.debug"
    if old not in src:
        fail("找不到 release 的默认 debug 签名行（%s），模板变了" % old)
    src = src.replace(old, release_body(kts, args.minify), 1)

    # 3) ABI 过滤
    if "abiFilters" in src:
        print("abiFilters 已存在，跳过")
    else:
        src = insert_after(src, r"^    defaultConfig\s*\{\s*$",
                           abi_block(kts, args.abis).rstrip("\n"), "defaultConfig {")

    open(path, "w", encoding="utf-8", newline="\n").write(src)
    print("注入完成 -> %s" % os.path.basename(path))


def inject_manifest_ble():
    """把蓝牙权限写进 AndroidManifest.xml（flutter create 生成的模板没有）。"""
    if not os.path.isfile(MANIFEST):
        fail("找不到 AndroidManifest.xml")
    src = open(MANIFEST, encoding="utf-8").read()
    if "BLUETOOTH_SCAN" in src:
        print("蓝牙权限已存在，跳过 manifest 注入")
        return
    if "xmlns:tools" not in src:
        anchor = 'xmlns:android="http://schemas.android.com/apk/res/android"'
        if anchor not in src:
            fail("manifest 的 xmlns:android 声明找不到，模板变了")
        src = src.replace(
            anchor,
            anchor + '\n    xmlns:tools="http://schemas.android.com/tools"',
            1,
        )
    if "<application" not in src:
        fail("manifest 里没有 <application>，模板变了")
    src = src.replace("<application", BLE_MANIFEST_BLOCK.strip("\n") + "\n\n    <application", 1)
    open(MANIFEST, "w", encoding="utf-8", newline="\n").write(src)
    print("已注入蓝牙权限 -> AndroidManifest.xml")


def verify_manifest():
    body = open(MANIFEST, encoding="utf-8").read()
    # ACCESS_FINE_LOCATION 是安卓 11 及以下扫 BLE 的硬要求（12+ 靠 neverForLocation 免掉）
    for token in ("BLUETOOTH_SCAN", "BLUETOOTH_CONNECT", "ACCESS_FINE_LOCATION",
                  "CAMERA", "android.hardware.bluetooth_le"):
        if token not in body:
            fail("manifest 校验失败，缺少：%s" % token)
    print("manifest 校验通过：蓝牙 + 定位(≤安卓11) + 相机权限齐了")


def verify(kts, args):
    path = KTS if kts else GRADLE
    body = open(path, encoding="utf-8").read()
    low = body.lower()
    echo = open(PROGUARD_DST, encoding="utf-8").read() if os.path.isfile(PROGUARD_DST) else ""
    checks = [
        ("签名文件", os.path.basename(args.keystore)),
        ("签名块", 'create("release")' if kts else "signingconfigs.release"),
        ("abiFilters", "abifilters"),
        ("我们的 ABI", args.abis[0]),
    ]
    if args.minify:
        checks += [("minify", "minify"), ("shrinkResources", "shrinkresources"),
                   ("proguard", "proguard-rules.pro")]
    for label, token in checks:
        if token.lower() not in low and token.lower() not in echo.lower():
            fail("注入后校验失败，缺少：%s（%s）" % (label, token))
    print("校验通过：%s  签名=%s  ABI=%s  R8=%s"
          % (os.path.basename(path), args.keystore, ",".join(args.abis),
             "开" if args.minify else "关"))


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--keystore", default="ci/ble-release.jks")
    p.add_argument("--alias", default="ble")
    p.add_argument("--store-pass", default="blebatch2026")
    p.add_argument("--key-pass", default="blebatch2026")
    p.add_argument("--abis", default="armeabi-v7a,arm64-v8a")
    p.add_argument("--no-minify", dest="minify", action="store_false")
    p.add_argument("--no-ble", dest="ble", action="store_false",
                   help="不注入蓝牙权限（纯离线工具用）")
    args = p.parse_args()
    args.abis = [a.strip() for a in args.abis.split(",") if a.strip()]

    jks = os.path.join(ROOT, args.keystore.replace("/", os.sep))
    if not os.path.isfile(jks):
        fail("缺少签名文件：%s" % args.keystore)
    if args.minify:
        if not os.path.isfile(PROGUARD_SRC):
            fail("缺少 ci/proguard-rules.pro")
        shutil.copyfile(PROGUARD_SRC, PROGUARD_DST)
        print("已复制 proguard-rules.pro ->", PROGUARD_DST)

    if os.path.isfile(KTS):
        kts = True
    elif os.path.isfile(GRADLE):
        kts = False
    else:
        fail("android/app 下既没有 build.gradle.kts 也没有 build.gradle")

    inject(kts, args)
    verify(kts, args)
    if args.ble:
        inject_manifest_ble()
        verify_manifest()


if __name__ == "__main__":
    main()
