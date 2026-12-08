#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""云端构建前注入 Android 发布签名 + R8 收缩配置。

背景：本仓库不带 android/ 目录，每次由 `flutter create` 现场生成骨架，
模板里 release 用的是随机 debug 签名（每次 CI 都不同 → 覆盖安装被拒）。
这里把固定的 ci/ble-release.jks 注入成 release 签名，并打开 minify +
shrinkResources + proguard 规则，把 APK 体积压下来。

同时兼容 build.gradle.kts（新模板）和 build.gradle（旧模板）。
"""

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

STORE_PASS = "blebatch2026"
KEY_ALIAS = "ble"

KTS_SIGNING = '''    signingConfigs {
        create("release") {
            storeFile = file("../../ci/ble-release.jks")
            storePassword = "%s"
            keyAlias = "%s"
            keyPassword = "%s"
        }
    }

''' % (STORE_PASS, KEY_ALIAS, STORE_PASS)

GROOVY_SIGNING = '''    signingConfigs {
        release {
            storeFile file("../../ci/ble-release.jks")
            storePassword "%s"
            keyAlias "%s"
            keyPassword "%s"
        }
    }

''' % (STORE_PASS, KEY_ALIAS, STORE_PASS)

# 12 空格缩进，与模板 release { } 块体一致
KTS_RELEASE_BODY = (
    'signingConfig = signingConfigs.getByName("release")\n'
    '            isMinifyEnabled = true\n'
    '            isShrinkResources = true\n'
    '            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), '
    '"proguard-rules.pro")'
)

GROOVY_RELEASE_BODY = (
    "signingConfig signingConfigs.release\n"
    "            minifyEnabled true\n"
    "            shrinkResources true\n"
    "            proguardFiles getDefaultProguardFile('proguard-android-optimize.txt'), "
    "'proguard-rules.pro'"
)


def fail(msg):
    print("!! " + msg)
    sys.exit(1)


def insert_signing(src, block):
    m = re.search(r"^android\s*\{\s*$", src, re.M)
    if not m:
        fail("找不到 `android {`，模板变了")
    return src[: m.end()] + "\n" + block.rstrip("\n") + "\n" + src[m.end():]


def inject_kts(path):
    src = open(path, encoding="utf-8").read()
    if 'signingConfigs.getByName("release")' in src:
        print("kts 已注入，跳过")
        return
    src = insert_signing(src, KTS_SIGNING)

    old = 'signingConfig = signingConfigs.getByName("debug")'
    if old not in src:
        old = "signingConfig = signingConfigs.debug"
    if old not in src:
        fail('kts: 找不到 signingConfig = ...("debug")，模板变了')
    src = src.replace(old, KTS_RELEASE_BODY, 1)
    open(path, "w", encoding="utf-8", newline="\n").write(src)
    print("kts 注入完成：release 签名 + minify + shrinkResources")


def inject_groovy(path):
    src = open(path, encoding="utf-8").read()
    if "signingConfigs.release" in src:
        print("groovy 已注入，跳过")
        return
    src = insert_signing(src, GROOVY_SIGNING)
    if "signingConfig signingConfigs.debug" not in src:
        fail("groovy: 找不到 signingConfig signingConfigs.debug，模板变了")
    src = src.replace("signingConfig signingConfigs.debug", GROOVY_RELEASE_BODY, 1)
    open(path, "w", encoding="utf-8", newline="\n").write(src)
    print("groovy 注入完成")


def main():
    if not os.path.isfile(PROGUARD_SRC):
        fail("缺少 ci/proguard-rules.pro")
    jks = os.path.join(ROOT, "ci", "ble-release.jks")
    if not os.path.isfile(jks):
        fail("缺少 ci/ble-release.jks")
    shutil.copyfile(PROGUARD_SRC, PROGUARD_DST)
    print("已复制 proguard-rules.pro ->", PROGUARD_DST)

    if os.path.isfile(KTS):
        target = KTS
        inject_kts(KTS)
    elif os.path.isfile(GRADLE):
        target = GRADLE
        inject_groovy(GRADLE)
    else:
        fail("android/app 下既没有 build.gradle.kts 也没有 build.gradle")

    body = open(target, encoding="utf-8").read().lower()
    sign_token = (
        "signingconfigs.release"
        if target.endswith(".gradle")
        else 'signingconfigs.getbyname("release")'
    )
    for token in ["ble-release.jks", "minify", "proguard-rules.pro", sign_token]:
        if token not in body:
            fail("注入后校验失败，缺少: " + token)
    print("注入校验通过:", target)


if __name__ == "__main__":
    main()
